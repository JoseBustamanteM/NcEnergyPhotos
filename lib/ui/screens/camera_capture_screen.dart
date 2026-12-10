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
    final tags = [
      ...kStageTags.where(_tags.contains),
      ...kDefaultTags.where((t) => !kStageTags.contains(t) && _tags.contains(t)),
    ];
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

  Future<void> _tapFocus(TapUpDetails d, BoxConstraints box) async {
    final c = _ctrl;
    if (c == null) return;
    final p = Offset(d.localPosition.dx / box.maxWidth, d.localPosition.dy / box.maxHeight);
    setState(() => _focusPoint = d.localPosition);
    _focusTimer?.cancel();
    _focusTimer = Timer(const Duration(milliseconds: 900), () {
      if (mounted) setState(() => _focusPoint = null);
    });
    try {
      await c.setFocusPoint(p);
      await c.setExposurePoint(p);
    } catch (_) {}
  }

  // ------------------------------------------------------------ UI
  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _exit();
      },
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Stack(
          fit: StackFit.expand,
          children: [
            _preview(),
            if (_flashOverlay) const ColoredBox(color: Colors.white54),
            SafeArea(
              child: Column(
                children: [
                  _topBar(),
                  _tagBar(),
                  const Spacer(),
                  _bottomBar(),
                ],
              ),
            ),
            if (_exiting) _savingOverlay(),
          ],
        ),
      ),
    );
  }

  Widget _preview() {
    final c = _ctrl;
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.no_photography_outlined, color: Colors.white70, size: 56),
            const SizedBox(height: 16),
            Text(_error!, textAlign: TextAlign.center, style: const TextStyle(color: Colors.white)),
            const SizedBox(height: 20),
            FilledButton(onPressed: _init, child: const Text('Reintentar')),
            const SizedBox(height: 8),
            TextButton(
              onPressed: () => _exit(fallback: true),
              child: const Text('Usar la cámara del sistema', style: TextStyle(color: Colors.white)),
            ),
          ]),
        ),
      );
    }
    if (c == null || !c.value.isInitialized) {
      return const Center(child: CircularProgressIndicator(color: Colors.white));
    }
    // La vista previa en vertical: ancho completo, alto según la relación.
    final ratio = 1 / c.value.aspectRatio;
    return Center(
      child: AspectRatio(
        aspectRatio: ratio,
        child: LayoutBuilder(
          builder: (_, box) => GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (d) => _tapFocus(d, box),
            onScaleStart: (_) => _zoomAtStart = _zoom,
            onScaleUpdate: (d) {
              if (d.pointerCount < 2) return;
              final z = (_zoomAtStart * d.scale).clamp(_minZoom, _maxZoom);
              if ((z - _zoom).abs() < 0.02) return;
              setState(() => _zoom = z);
              c.setZoomLevel(z).catchError((_) {});
            },
            child: Stack(children: [
              Positioned.fill(child: CameraPreview(c)),
              if (_focusPoint != null)
                Positioned(
                  left: _focusPoint!.dx - 30,
                  top: _focusPoint!.dy - 30,
                  child: Container(
                    width: 60,
                    height: 60,
                    decoration: BoxDecoration(
                      border: Border.all(color: Colors.amber, width: 2),
                      borderRadius: BorderRadius.circular(8),
                    ),
                  ),
                ),
              if (_zoom > _minZoom + 0.05)
                Positioned(
                  bottom: 12,
                  left: 0,
                  right: 0,
                  child: Center(child: _pill('${_zoom.toStringAsFixed(1)}×')),
                ),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _pill(String text) => Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        decoration: BoxDecoration(color: Colors.black54, borderRadius: BorderRadius.circular(12)),
        child: Text(text, style: const TextStyle(color: Colors.white, fontSize: 13)),
      );

  Widget _topBar() {
    final flashIcon = switch (_flash) {
      FlashMode.off => Icons.flash_off,
      FlashMode.auto => Icons.flash_auto,
      FlashMode.always => Icons.flash_on,
      _ => Icons.highlight,
    };
    return Container(
      color: Colors.black45,
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 2),
      child: Row(children: [
        TextButton.icon(
          onPressed: _exit,
          style: TextButton.styleFrom(foregroundColor: Colors.white),
          icon: const Icon(Icons.close),
          label: const Text('Salir', style: TextStyle(fontSize: 16)),
        ),
        Expanded(
          child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
            const Icon(Icons.folder, color: Color(0xFFF6B91B), size: 18),
            const SizedBox(width: 6),
            Flexible(
              child: Text(widget.destinationLabel,
                  overflow: TextOverflow.ellipsis, style: const TextStyle(color: Colors.white)),
            ),
          ]),
        ),
        IconButton(
          tooltip: 'Flash',
          onPressed: _ctrl == null ? null : _cycleFlash,
          icon: Icon(flashIcon, color: Colors.white),
        ),
      ]),
    );
  }

  Widget _tagBar() {
    Widget chip(String t, {bool big = false}) {
      final on = _tags.contains(t);
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: big ? 4 : 0).copyWith(right: big ? 4 : 6),
        child: GestureDetector(
          onTap: () => _toggleTag(t),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: EdgeInsets.symmetric(horizontal: big ? 4 : 14, vertical: big ? 10 : 8),
            alignment: big ? Alignment.center : null,
            decoration: BoxDecoration(
              color: on ? const Color(0xFFF6B91B) : Colors.black54,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: on ? const Color(0xFFF6B91B) : Colors.white38),
            ),
            child: Text(t,
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: TextStyle(
                  fontSize: big ? 16 : 14,
                  color: on ? Colors.black : Colors.white,
                  fontWeight: on ? FontWeight.bold : FontWeight.normal,
                )),
          ),
        ),
      );
    }

    final others = kDefaultTags.where((t) => !kStageTags.contains(t)).toList();
    return Container(
      color: Colors.black26,
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(children: [for (final t in kStageTags) Expanded(child: chip(t, big: true))]),
        ),
        const SizedBox(height: 6),
        SizedBox(
          height: 36,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 8),
            children: [for (final t in others) chip(t)],
          ),
        ),
      ]),
    );
  }

  Widget _bottomBar() {
    final ready = _ctrl?.value.isInitialized ?? false;
    final label = _tags.isEmpty
        ? 'Sin etiqueta'
        : [
            ...kStageTags.where(_tags.contains),
            ...kDefaultTags.where((t) => !kStageTags.contains(t) && _tags.contains(t)),
          ].join(' · ');
    return Container(
      color: Colors.black45,
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text(label, style: const TextStyle(color: Colors.white70)),
        const SizedBox(height: 10),
        Row(children: [
          // Última foto + contador
          SizedBox(width: 64, height: 64, child: _lastThumb()),
          Expanded(
            child: Center(
              child: GestureDetector(
                onTap: ready ? _shoot : null,
                child: Container(
                  width: 78,
                  height: 78,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: Colors.white, width: 5),
                  ),
                  padding: const EdgeInsets.all(4),
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: ready ? Colors.white : Colors.white30,
                    ),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(
            width: 64,
            child: _pending > 0
                ? const Center(
                    child: SizedBox(
                        width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)))
                : null,
          ),
        ]),
      ]),
    );
  }

  Widget _lastThumb() {
    final last = _last;
    final count = _saved + _pending;
    if (count == 0) return const SizedBox();
    return Stack(clipBehavior: Clip.none, children: [
      Positioned.fill(
        child: ClipRRect(
          borderRadius: BorderRadius.circular(8),
          child: last == null
              ? const ColoredBox(color: Colors.white12)
              : Image.file(_s.photos.fileOf(last),
                  key: ValueKey(last.id),
                  fit: BoxFit.cover,
                  cacheWidth: 160,
                  errorBuilder: (_, _, _) => const ColoredBox(color: Colors.white12)),
        ),
      ),
      Positioned(
        right: -6,
        top: -6,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
          decoration: BoxDecoration(color: const Color(0xFFF6B91B), borderRadius: BorderRadius.circular(10)),
          child: Text('$count', style: const TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
        ),
      ),
    ]);
  }

  Widget _savingOverlay() => ColoredBox(
        color: Colors.black87,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const CircularProgressIndicator(color: Colors.white),
            const SizedBox(height: 16),
            Text(_pending > 0 ? 'Guardando $_pending foto(s)…' : 'Listo',
                style: const TextStyle(color: Colors.white, fontSize: 16)),
          ]),
        ),
      );
}
