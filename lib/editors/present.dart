import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import '../core/models.dart';
import '../ui/kit.dart';
import '../ui/render.dart';

/// Full-screen slide show with a presenter view: notes, timer and next slide.
class PresentPage extends StatefulWidget {
  const PresentPage({super.key, required this.deck, required this.images, this.start = 0});
  final DeckContent deck;
  final ImageCache2 images;
  final int start;
  @override
  State<PresentPage> createState() => _PresentPageState();
}

class _PresentPageState extends State<PresentPage> {
  late final List<Slide> _slides = widget.deck.slides.where((s) => !s.hidden).toList();
  late int _at;
  bool _forward = true;
  bool _controls = false;
  bool _presenter = false;
  bool _pointerOn = false;

  /// Black screen while the speaker wants the audience's attention.
  bool _dark = false;
  Timer? _idle;
  Offset? _pointer;
  final _clock = Stopwatch()..start();
  late final Timer _timer;

  /// Index of the slide on show.
  int get position => _at;

  @override
  void initState() {
    super.initState();
    final from = widget.deck.slides.skip(widget.start).where((s) => !s.hidden).firstOrNull;
    _at = from == null ? 0 : _slides.indexOf(from);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setPreferredOrientations([DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_presenter && mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    _idle?.cancel();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    SystemChrome.setPreferredOrientations([]);
    super.dispose();
  }

  void _go(int by) {
    if (_dark) return setState(() => _dark = false);
    final next = _at + by;
    if (next < 0) return;
    // One step past the last slide shows the end screen, the next one leaves.
    if (next > _slides.length) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      _forward = by > 0;
      _at = next;
    });
  }

  void _jump(int to) => setState(() {
        _dark = false;
        _forward = to > _at;
        _at = to;
      });

  /// Moving the mouse shows the controls for a moment.
  void _hover(PointerHoverEvent e) {
    if (e.kind != PointerDeviceKind.mouse) return;
    _idle?.cancel();
    _idle = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _controls = false);
    });
    if (!_controls || _pointerOn) {
      setState(() {
        _controls = true;
        if (_pointerOn) _pointer = e.localPosition;
      });
    }
  }

  String get _time {
    final s = _clock.elapsed.inSeconds;
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }

  Widget _transition(Widget child, Animation<double> a, String kind) => switch (kind) {
        'none' => child,
        'slide' => SlideTransition(position: Tween(begin: Offset(_forward ? 1 : -1, 0), end: Offset.zero).animate(CurvedAnimation(parent: a, curve: Curves.easeOutCubic)), child: child),
        'zoom' => FadeTransition(opacity: a, child: ScaleTransition(scale: Tween(begin: 0.85, end: 1.0).animate(CurvedAnimation(parent: a, curve: Curves.easeOut)), child: child)),
        _ => FadeTransition(opacity: a, child: child),
      };

  Widget _stage() {
    final end = _at >= _slides.length;
    final kind = end ? 'fade' : _slides[_at].transition;
    final still = MediaQuery.disableAnimationsOf(context) || kind == 'none';
    return ClipRect(
      child: AnimatedSwitcher(
        duration: Duration(milliseconds: still ? 0 : 380),
        transitionBuilder: (child, a) => _transition(child, a, kind),
        child: end
            ? const Center(key: ValueKey('end'), child: Text('End of presentation. Tap to close.', style: TextStyle(color: Colors.white70, fontSize: 18)))
            : Center(key: ValueKey(_slides[_at].id), child: SlideView(slide: _slides[_at], theme: widget.deck.theme, images: widget.images)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.arrowRight): () => _go(1),
          const SingleActivator(LogicalKeyboardKey.arrowDown): () => _go(1),
          const SingleActivator(LogicalKeyboardKey.pageDown): () => _go(1),
          const SingleActivator(LogicalKeyboardKey.space): () => _go(1),
          const SingleActivator(LogicalKeyboardKey.enter): () => _go(1),
          const SingleActivator(LogicalKeyboardKey.keyN): () => _go(1),
          const SingleActivator(LogicalKeyboardKey.keyP): () => _go(-1),
          const SingleActivator(LogicalKeyboardKey.backspace): () => _go(-1),
          const SingleActivator(LogicalKeyboardKey.home): () => _jump(0),
          const SingleActivator(LogicalKeyboardKey.end): () => _jump(_slides.length - 1),
          const SingleActivator(LogicalKeyboardKey.keyB): () => setState(() => _dark = !_dark),
          const SingleActivator(LogicalKeyboardKey.period): () => setState(() => _dark = !_dark),
          const SingleActivator(LogicalKeyboardKey.keyS): () => setState(() => _presenter = !_presenter),
          const SingleActivator(LogicalKeyboardKey.keyL): () => setState(() {
                _pointerOn = !_pointerOn;
                _pointer = null;
              }),
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _go(-1),
          const SingleActivator(LogicalKeyboardKey.arrowUp): () => _go(-1),
          const SingleActivator(LogicalKeyboardKey.pageUp): () => _go(-1),
          const SingleActivator(LogicalKeyboardKey.escape): () => Navigator.pop(context),
        },
        child: Focus(
          autofocus: true,
          child: Scaffold(
            backgroundColor: Colors.black,
            body: _presenter ? _presenterView() : _audienceView(),
          ),
        ),
      );

  Widget _audienceView() => LayoutBuilder(
        builder: (context, box) => MouseRegion(
          cursor: _controls && !_pointerOn ? SystemMouseCursors.basic : SystemMouseCursors.none,
          onHover: _hover,
          child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onSecondaryTap: () => _go(-1),
          onTapUp: (d) => _go(d.localPosition.dx < box.maxWidth * 0.25 ? -1 : 1),
          onLongPress: () => setState(() => _controls = !_controls),
          onPanUpdate: (d) {
            if (_pointerOn) setState(() => _pointer = d.localPosition);
          },
          onPanEnd: (d) {
            if (_pointerOn) return setState(() => _pointer = null);
            final v = d.velocity.pixelsPerSecond;
            if (v.dx.abs() > 200 && v.dx.abs() > v.dy.abs()) _go(v.dx < 0 ? 1 : -1);
            if (v.dy.abs() > 300 && v.dy.abs() > v.dx.abs()) setState(() => _controls = !_controls);
          },
          child: Stack(fit: StackFit.expand, children: [
            _stage(),
            if (_dark) const ColoredBox(color: Colors.black),
            if (_pointer != null)
              Positioned(
                left: _pointer!.dx - 9,
                top: _pointer!.dy - 9,
                child: IgnorePointer(
                    child: Container(
                        width: 18,
                        height: 18,
                        decoration: const BoxDecoration(color: Color(0xFFFF2D3D), shape: BoxShape.circle, boxShadow: [BoxShadow(color: Color(0x99FF2D3D), blurRadius: 14, spreadRadius: 4)]))),
              ),
            if (_controls) Align(alignment: Alignment.bottomCenter, child: _bar()),
          ]),
        ),
        ),
      );

  Widget _bar() => SafeArea(
        child: Container(
          margin: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: const Color(0xE6141A2B), borderRadius: BorderRadius.circular(16)),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            IconButton(tooltip: 'Previous', color: Colors.white, icon: const Icon(Icons.chevron_left_rounded), onPressed: () => _go(-1)),
            Text('${(_at + 1).clamp(1, _slides.length)} of ${_slides.length}', style: const TextStyle(color: Colors.white)),
            IconButton(tooltip: 'Next', color: Colors.white, icon: const Icon(Icons.chevron_right_rounded), onPressed: () => _go(1)),
            IconButton(
                tooltip: 'Pointer',
                color: _pointerOn ? const Color(0xFFFF5A66) : Colors.white,
                icon: const Icon(Icons.my_location_rounded),
                onPressed: () => setState(() {
                      _pointerOn = !_pointerOn;
                      _pointer = null;
                    })),
            IconButton(tooltip: 'Presenter view', color: Colors.white, icon: const Icon(Icons.speaker_notes_outlined), onPressed: () => setState(() => _presenter = !_presenter)),
            IconButton(tooltip: 'Close', color: Colors.white, icon: const Icon(Icons.close_rounded), onPressed: () => Navigator.pop(context)),
          ]),
        ),
      );

  Widget _presenterView() {
    final now = _at < _slides.length ? _slides[_at] : null;
    final next = _at + 1 < _slides.length ? _slides[_at + 1] : null;
    return SafeArea(
      child: Column(children: [
        Expanded(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Expanded(flex: 3, child: GestureDetector(onTap: () => _go(1), child: _stage())),
              const SizedBox(width: 14),
              Expanded(
                flex: 2,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(_time, style: const TextStyle(color: Colors.white, fontSize: 26, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 8),
                  if (next != null) ...[
                    const Text('Next', style: TextStyle(color: Colors.white70)),
                    const SizedBox(height: 4),
                    SizedBox(height: 90, child: SlideView(slide: next, theme: widget.deck.theme, images: widget.images)),
                    const SizedBox(height: 10),
                  ],
                  Expanded(
                    child: SingleChildScrollView(
                        child: Text(now == null || now.notes.isEmpty ? 'No notes for this slide.' : now.notes, style: const TextStyle(color: Colors.white, fontSize: 17, height: 1.4))),
                  ),
                ]),
              ),
            ]),
          ),
        ),
        _bar(),
      ]),
    );
  }
}
