import 'dart:typed_data';

import 'package:flutter/material.dart';

/// A snapshot of one clip at one timeline position. Dragging only changes
/// the clip rectangle, so it never requests another decode or edits the project.
class EffectComparison extends StatefulWidget {
  const EffectComparison({required this.load, super.key});
  final Future<List<Uint8List>> Function() load;

  @override
  State<EffectComparison> createState() => _EffectComparisonState();
}

class _EffectComparisonState extends State<EffectComparison> {
  late Future<List<Uint8List>> _frames = widget.load();
  double _split = .5;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(
          backgroundColor: Colors.black,
          foregroundColor: Colors.white,
          leading: const CloseButton(),
          title: const Text('Compare effects'),
        ),
        body: SafeArea(
          child: FutureBuilder<List<Uint8List>>(
            future: _frames,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return Center(
                    child: TextButton.icon(
                  onPressed: () {
                    final retry = widget.load();
                    setState(() {
                      _frames = retry;
                    });
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('Frame unavailable. Retry'),
                ));
              }
              final frames = snapshot.data;
              if (frames == null) {
                return const Center(
                    child: CircularProgressIndicator(color: Colors.white));
              }
              if (frames.length != 2) {
                // The bridge guarantees a before/after pair; anything
                // else is shown through the same retry affordance as a
                // load failure instead of indexing past the list.
                return Center(
                    child: TextButton.icon(
                  onPressed: () {
                    final retry = widget.load();
                    setState(() {
                      _frames = retry;
                    });
                  },
                  icon: const Icon(Icons.refresh),
                  label: const Text('Frame unavailable. Retry'),
                ));
              }
              // Frame 0 is the clip without its effects, frame 1 with
              // them (everything else — other layers, text, LUT — is
              // common to both). When they are byte-identical the clip
              // has no visible effect at this frame; say so instead of
              // implying a Before/After difference the slider cannot show.
              final identical = _sameBytes(frames[0], frames[1]);
              Widget image(int index) => Image.memory(
                    frames[index],
                    fit: BoxFit.contain,
                    gaplessPlayback: true,
                    errorBuilder: (_, __, ___) =>
                        const Center(child: Text('Cannot display frame')),
                  );
              return Column(children: [
                if (identical)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
                    child: Text(
                      'No visible difference at this frame — this clip has no visible effects here.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white70, fontSize: 13),
                    ),
                  ),
                Expanded(child: LayoutBuilder(builder: (context, box) {
                  void move(Offset point) => setState(
                      () => _split = (point.dx / box.maxWidth).clamp(0.0, 1.0));
                  final x = box.maxWidth * _split;
                  return GestureDetector(
                    key: const ValueKey('comparison-divider'),
                    behavior: HitTestBehavior.opaque,
                    onHorizontalDragUpdate: (event) =>
                        move(event.localPosition),
                    onTapUp: (event) => move(event.localPosition),
                    child: Stack(fit: StackFit.expand, children: [
                      image(1),
                      ClipRect(clipper: _Reveal(_split), child: image(0)),
                      if (_split > 0 && _split < 1) ...[
                        Positioned(
                            left: x - 1,
                            top: 0,
                            bottom: 0,
                            width: 2,
                            child: const ColoredBox(color: Colors.white)),
                        Positioned(
                            left: x - 16,
                            top: box.maxHeight / 2 - 16,
                            child: const CircleAvatar(
                                radius: 16,
                                backgroundColor: Colors.white,
                                child: Icon(Icons.swap_horiz_rounded,
                                    color: Colors.black, size: 21))),
                      ],
                    ]),
                  );
                })),
                Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      for (final item in const [
                        ('Before', 1.0),
                        ('Split', .5),
                        ('After', 0.0)
                      ])
                        TextButton(
                          onPressed: () => setState(() => _split = item.$2),
                          style: TextButton.styleFrom(
                            foregroundColor: _split == item.$2
                                ? Colors.white
                                : Colors.white70,
                            backgroundColor: _split == item.$2
                                ? Colors.white12
                                : Colors.transparent,
                          ),
                          child: Text(item.$1),
                        ),
                    ]),
              ]);
            },
          ),
        ),
      );
}

bool _sameBytes(Uint8List a, Uint8List b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

class _Reveal extends CustomClipper<Rect> {
  const _Reveal(this.fraction);
  final double fraction;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);

  @override
  bool shouldReclip(_Reveal oldClipper) => oldClipper.fraction != fraction;
}
