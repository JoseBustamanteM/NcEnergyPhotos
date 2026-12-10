import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../models/folder.dart';
import '../../models/photo.dart';
import '../../models/project.dart';
import '../../services/app_services.dart';
import '../theme.dart';

/// Etapas: se elige una (o ninguna) y queda puesta para todas las fotos.
const kStageTags = ['Antes', 'Durante', 'Después'];

class CameraCaptureResult {
  const CameraCaptureResult({required this.saved, required this.failed, required this.tags, this.fallback = false});
  final int saved;
  final int failed;

  /// Etiquetas elegidas al salir (se recuerdan para la próxima vez).
  final Set<String> tags;

  /// La cámara integrada no funcionó: usar la cámara del sistema.
  final bool fallback;
}

/// Cámara integrada en modo ráfaga: se eligen las etiquetas arriba (Antes /
/// Durante / Después, Poste, …) y se pueden tomar todas las fotos seguidas.
/// Cada foto se guarda en segundo plano con las etiquetas activas en ese
/// momento. "Salir" vuelve a la carpeta.
class CameraCaptureScreen extends StatefulWidget {
  const CameraCaptureScreen({
    super.key,
    required this.project,
    required this.folder,
    required this.destinationLabel,
    this.initialTags = const {},
  });

  final Project project;
  final Folder? folder;
  final String destinationLabel;
  final Set<String> initialTags;

  @override
  State<CameraCaptureScreen> createState() => _CameraCaptureScreenState();
}

class _CameraCaptureScreenState extends State<CameraCaptureScreen> with WidgetsBindingObserver {
  CameraController? _ctrl;
  List<CameraDescription> _cameras = const [];
  String? _error;
  bool _initializing = false;

  late final Set<String> _tags = {...widget.initialTags};
  FlashMode _flash = FlashMode.off;
  double _minZoom = 1, _maxZoom = 1, _zoom = 1, _zoomAtStart = 1;
  Offset? _focusPoint;
  Timer? _focusTimer;

  // Cola de guardado: la captura es inmediata, el procesamiento va detrás.
  Future<void> _queue = Future.value();
  int _pending = 0;
  int _saved = 0;
  int _failed = 0;
  Photo? _last;
  bool _flashOverlay = false;
  bool _exiting = false;

  AppServices get _s => context.read<AppServices>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    WakelockPlus.enable().catchError((_) {});
    _init();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setPreferredOrientations([]);
    WakelockPlus.disable().catchError((_) {});
    _focusTimer?.cancel();
    _ctrl?.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _ctrl;
    if (state == AppLifecycleState.inactive || state == AppLifecycleState.paused) {
      if (c != null) {
        _ctrl = null;
        if (mounted) setState(() {});
        c.dispose();
      }
    } else if (state == AppLifecycleState.resumed && _ctrl == null && !_exiting) {
      _init();
    }
  }

  Future<void> _init() async {
    if (_initializing) return;
    _initializing = true;
    try {
      if (_cameras.isEmpty) _cameras = await availableCameras();
      final back = _cameras.where((c) => c.lensDirection == CameraLensDirection.back).firstOrNull ??
          _cameras.firstOrNull;
      if (back == null) throw CameraException('NoCamera', 'Este dispositivo no tiene cámara.');
      final c = CameraController(back, ResolutionPreset.max,
          enableAudio: false, imageFormatGroup: ImageFormatGroup.jpeg);
      await c.initialize();
      try {
        await c.setFlashMode(_flash);
        _minZoom = await c.getMinZoomLevel();
        _maxZoom = await c.getMaxZoomLevel();
        _zoom = _zoom.clamp(_minZoom, _maxZoom);
        if (_zoom != 1) await c.setZoomLevel(_zoom);
      } catch (_) {}
      if (!mounted || _exiting) {
        await c.dispose();
        return;
      }
      setState(() {
        _ctrl = c;
        _error = null;
      });
    } on CameraException catch (e) {
      if (mounted) setState(() => _error = _describe(e));
    } catch (e) {
      if (mounted) setState(() => _error = 'No se pudo abrir la cámara: $e');
    } finally {
      _initializing = false;
    }
  }

  String _describe(CameraException e) {
    switch (e.code) {
      case 'CameraAccessDenied':
      case 'CameraAccessDeniedWithoutPrompt':
      case 'CameraAccessRestricted':
        return 'La app no tiene permiso para usar la cámara.\n'
            'Actívalo en Ajustes del teléfono → Aplicaciones → NC Energy Fotos → Permisos.';
      default:
        return 'No se pudo abrir la cámara (${e.code}). ${e.description ?? ''}';
    }
  }

  // ------------------------------------------------------------ Captura
  Future<void> _shoot() async {
    final c = _ctrl;
    if (c == null || !c.value.isInitialized || c.value.isTakingPicture || _exiting) return;
    HapticFeedback.mediumImpact();
    setState(() => _flashOverlay = true);
    Future.delayed(const Duration(milliseconds: 90), () {
      if (mounted) setState(() => _flashOverlay = false);
    });
    final XFile shot;
    try {
      shot = await c.takePicture();
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('No se tomó la foto: $e')));
      }
      return;
    }
    final tags = _orderedTags;
    setState(() => _pending++);
    _queue = _queue.then((_) => _save(shot.path, tags));
  }

  Future<void> _save(String path, List<String> tags) async {
    final s = _s;
    try {
      final photo = await s.photos.addPhoto(
        project: widget.project,
        folder: widget.folder,
        sourcePath: path,
        source: PhotoSource.camara,
        tags: tags,
      );
      _saved++;
      _last = photo;
    } catch (_) {
      _failed++;
    } finally {
      try {
        await File(path).delete();
      } catch (_) {}
      _pending--;
      if (mounted) setState(() {});
    }
  }

  Future<void> _exit({bool fallback = false}) async {
    if (_exiting) return;
    setState(() => _exiting = true);
    final c = _ctrl;
    _ctrl = null;
    await c?.dispose();
    await _queue;
    if (!mounted) return;
    Navigator.of(context).pop(CameraCaptureResult(saved: _saved, failed: _failed, tags: _tags, fallback: fallback));
  }

  void _toggleTag(String t) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_tags.contains(t)) {
        _tags.remove(t);
      } else {
        if (kStageTags.contains(t)) _tags.removeAll(kStageTags); // una sola etapa
        _tags.add(t);
      }
    });
  }

  Future<void> _cycleFlash() async {
    final next = switch (_flash) {
      FlashMode.off => FlashMode.auto,
      FlashMode.auto => FlashMode.always,
      FlashMode.always => FlashMode.torch,
      _ => FlashMode.off,
    };
    try {
      await _ctrl?.setFlashMode(next);
      setState(() => _flash = next);
    } catch (_) {}
  }

  /// Enfoque al tocar. La vista previa se recorta para llenar el recuadro
  /// (como "cover"), así que se corrige el punto según ese recorte.
  Future<void> _tapFocus(TapUpDetails d, Size box) async {
    final c = _ctrl;
    if (c == null || !c.value.isInitialized) return;
    final pw = 1.0, ph = c.value.aspectRatio; // vertical: ancho 1, alto = relación
    final scale = (box.width / pw) > (box.height / ph) ? box.width / pw : box.height / ph;
    final dw = pw * scale, dh = ph * scale;
    final x = ((d.localPosition.dx - (box.width - dw) / 2) / dw).clamp(0.0, 1.0);
    final y = ((d.localPosition.dy - (box.height - dh) / 2) / dh).clamp(0.0, 1.0);
    setState(() => _focusPoint = d.localPosition);
    _focusTimer?.cancel();
    _focusTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _focusPoint = null);
    });
    try {
      await c.setFocusPoint(Offset(x, y));
      await c.setExposurePoint(Offset(x, y));
    } catch (_) {}
  }

  List<String> get _orderedTags => [
        ...kStageTags.where(_tags.contains),
        ...kDefaultTags.where((t) => !kStageTags.contains(t) && _tags.contains(t)),
      ];

  // ------------------------------------------------------------ UI
  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: Scaffold(
        backgroundColor: NcColors.bg,
        body: Stack(children: [
          Column(children: [
            _topBar(),
            Expanded(
              child: Stack(fit: StackFit.expand, children: [
                _preview(),
                if (_flashOverlay) const ColoredBox(color: Colors.white54),
                if (_ctrl != null && _tags.isNotEmpty)
                  Positioned(left: 12, bottom: 12, child: _pill(_orderedTags.join(' · '))),
                if (_zoom > _minZoom + 0.05)
                  Positioned(right: 12, bottom: 12, child: _pill('${_zoom.toStringAsFixed(1)}×')),
              ]),
            ),
            _panel(),
          ]),
          if (_exiting) _savingOverlay(),
        ]),
      ),
    );
  }

  Widget _preview() {
    final c = _ctrl;
    if (_error != null) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.no_photography_outlined, color: NcColors.muted, size: 52),
            const SizedBox(height: 14),
            Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: NcColors.text)),
            const SizedBox(height: 18),
            FilledButton(onPressed: _init, child: const Text('Reintentar')),
            const SizedBox(height: 6),
            TextButton(onPressed: () => _exit(fallback: true), child: const Text('Usar la cámara del sistema')),
          ]),
        ),
      );
    }
    if (c == null || !c.value.isInitialized) {
      return const ColoredBox(color: Colors.black, child: Center(child: CircularProgressIndicator()));
    }
    return LayoutBuilder(
      builder: (_, box) {
        final size = Size(box.maxWidth, box.maxHeight);
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (d) => _tapFocus(d, size),
          onScaleStart: (_) => _zoomAtStart = _zoom,
          onScaleUpdate: (d) {
            if (d.pointerCount < 2) return;
            final z = (_zoomAtStart * d.scale).clamp(_minZoom, _maxZoom);
            if ((z - _zoom).abs() < 0.02) return;
            setState(() => _zoom = z);
            c.setZoomLevel(z).catchError((_) {});
          },
          child: Stack(children: [
            Positioned.fill(
              child: ClipRect(
                child: FittedBox(
                  fit: BoxFit.cover,
                  child: SizedBox(width: 1000, height: 1000 * c.value.aspectRatio, child: CameraPreview(c)),
                ),
              ),
            ),
            if (_focusPoint != null)
              Positioned(
                left: _focusPoint!.dx - 30,
                top: _focusPoint!.dy - 30,
                child: Container(
                  width: 60,
                  height: 60,
                  decoration: BoxDecoration(
                    border: Border.all(color: NcColors.gold, width: 2),
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
          ]),
        );
      },
    );
  }

  Widget _pill(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.65), borderRadius: BorderRadius.circular(10)),
        child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w700)),
      );

  Widget _topBar() {
    final flashIcon = switch (_flash) {
      FlashMode.off => Icons.flash_off,
      FlashMode.auto => Icons.flash_auto,
      FlashMode.always => Icons.flash_on,
      _ => Icons.highlight,
    };
    return Container(
      decoration: const BoxDecoration(
        color: NcColors.black,
        border: Border(bottom: BorderSide(color: NcColors.gold, width: 2)),
      ),
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Row(children: [
            FilledButton(
              onPressed: _exit,
              style: FilledButton.styleFrom(minimumSize: const Size(0, 44), padding: const EdgeInsets.symmetric(horizontal: 18)),
              child: const Text('Salir'),
            ),
            Expanded(
              child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
                const Icon(Icons.folder, color: NcColors.gold, size: 18),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(widget.destinationLabel,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(color: NcColors.text, fontSize: 15, fontWeight: FontWeight.w700)),
                ),
              ]),
            ),
            IconButton(
              tooltip: 'Flash',
              style: IconButton.styleFrom(backgroundColor: NcColors.surfaceHigh),
              onPressed: _ctrl == null ? null : _cycleFlash,
              icon: Icon(flashIcon, color: NcColors.text),
            ),
          ]),
        ),
      ),
    );
  }

  /// Panel inferior: etapa (grande), etiquetas y disparador.
  Widget _panel() {
    final ready = _ctrl?.value.isInitialized ?? false;
    final others = kDefaultTags.where((t) => !kStageTags.contains(t)).toList();
    Widget stage(String t) {
      final on = _tags.contains(t);
      return Expanded(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: SizedBox(
            height: 58,
            child: on
                ? FilledButton(
                    onPressed: () => _toggleTag(t),
                    style: FilledButton.styleFrom(padding: EdgeInsets.zero, shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14))),
                    child: FittedBox(child: Text(t, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
                  )
                : OutlinedButton(
                    onPressed: () => _toggleTag(t),
                    style: OutlinedButton.styleFrom(
                      padding: EdgeInsets.zero,
                      foregroundColor: NcColors.text,
                      side: BorderSide(color: NcColors.gold.withValues(alpha: 0.5), width: 1.5),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                    ),
                    child: FittedBox(child: Text(t, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700))),
                  ),
          ),
        ),
      );
    }

    Widget chip(String t) {
      final on = _tags.contains(t);
      return Padding(
        padding: const EdgeInsets.only(right: 6),
        child: Material(
          color: on ? NcColors.gold : NcColors.surfaceHigh,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _toggleTag(t),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
              child: Text(t,
                  style: TextStyle(
                    fontSize: 14,
                    color: on ? NcColors.onGold : NcColors.text,
                    fontWeight: on ? FontWeight.w800 : FontWeight.w500,
                  )),
            ),
          ),
        ),
      );
    }

    return Container(
      color: NcColors.bg,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [for (final t in kStageTags) stage(t)]),
            const SizedBox(height: 10),
            SizedBox(
              height: 38,
              child: ListView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 4),
                children: [for (final t in others) chip(t)],
              ),
            ),
            const SizedBox(height: 14),
            Row(children: [
              SizedBox(width: 76, height: 64, child: Align(alignment: Alignment.centerLeft, child: _lastThumb())),
              Expanded(
                child: Center(
                  child: Semantics(
                    button: true,
                    label: 'Tomar foto',
                    child: GestureDetector(
                      onTap: ready ? _shoot : null,
                      child: Container(
                        width: 84,
                        height: 84,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          border: Border.all(color: NcColors.gold, width: 5),
                        ),
                        padding: const EdgeInsets.all(5),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: ready ? Colors.white : Colors.white24,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 76,
                child: Center(
                  child: _pending > 0
                      ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text('${_zoom.toStringAsFixed(_zoom == _zoom.roundToDouble() ? 0 : 1)}×',
                          style: const TextStyle(color: NcColors.goldSoft, fontSize: 15, fontWeight: FontWeight.w800)),
                ),
              ),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _lastThumb() {
    final last = _last;
    final count = _saved + _pending;
    if (count == 0) return const SizedBox();
    return SizedBox(
      width: 58,
      height: 58,
      child: Stack(clipBehavior: Clip.none, children: [
        Positioned.fill(
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: NcColors.gold, width: 2),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: last == null
                  ? const ColoredBox(color: NcColors.surfaceHigh)
                  : Image.file(_s.photos.fileOf(last),
                      key: ValueKey(last.id),
                      fit: BoxFit.cover,
                      cacheWidth: 160,
                      errorBuilder: (_, _, _) => const ColoredBox(color: NcColors.surfaceHigh)),
            ),
          ),
        ),
        Positioned(
          right: -8,
          top: -8,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(color: NcColors.gold, borderRadius: BorderRadius.circular(10)),
            child: Text('$count', style: const TextStyle(color: NcColors.onGold, fontWeight: FontWeight.w800)),
          ),
        ),
      ]),
    );
  }

  Widget _savingOverlay() => ColoredBox(
        color: Colors.black87,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 16),
            Text(_pending > 0 ? 'Guardando $_pending foto(s)…' : 'Listo',
                style: const TextStyle(color: Colors.white, fontSize: 16)),
          ]),
        ),
      );
}
