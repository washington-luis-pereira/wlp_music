part of '../main.dart';

class _FolderLegendItem extends StatelessWidget {
  const _FolderLegendItem({
    required this.color,
    required this.icon,
    required this.label,
  });

  final Color color;
  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: color),
          const SizedBox(width: 4),
          Text(label, style: const TextStyle(fontSize: 10)),
        ],
      );
}

class _VolumeSlider extends StatefulWidget {
  const _VolumeSlider({
    required this.value,
    required this.onChanged,
    required this.onChangeEnd,
  });

  final double value;
  final ValueChanged<double> onChanged;
  final ValueChanged<double> onChangeEnd;

  @override
  State<_VolumeSlider> createState() => _VolumeSliderState();
}

class _VolumeSliderState extends State<_VolumeSlider> {
  late double _value = widget.value;

  @override
  void didUpdateWidget(covariant _VolumeSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.value != widget.value) _value = widget.value;
  }

  @override
  Widget build(BuildContext context) => Slider(
        value: _value,
        onChanged: (next) {
          setState(() => _value = next);
          widget.onChanged(next);
        },
        onChangeEnd: widget.onChangeEnd,
      );
}

class _SeekSlider extends StatefulWidget {
  const _SeekSlider({
    required this.maxMs,
    required this.positionMs,
    required this.onSeek,
  });

  final double maxMs;
  final double positionMs;
  final ValueChanged<double> onSeek;

  @override
  State<_SeekSlider> createState() => _SeekSliderState();
}

class _SeekSliderState extends State<_SeekSlider> {
  double? _draggingMs;

  @override
  void didUpdateWidget(covariant _SeekSlider oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.maxMs != widget.maxMs) _draggingMs = null;
  }

  @override
  Widget build(BuildContext context) {
    final max = widget.maxMs > 0 ? widget.maxMs : 1.0;
    final value = (_draggingMs ?? widget.positionMs).clamp(0.0, max);

    return SliderTheme(
      data: SliderThemeData(
        trackHeight: 3,
        activeTrackColor: lime,
        inactiveTrackColor: const Color(0xFF353644),
        thumbColor: lime,
        thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 5),
        overlayShape: SliderComponentShape.noOverlay,
      ),
      child: Slider(
        min: 0,
        max: max,
        value: value,
        onChanged: (next) => setState(() => _draggingMs = next),
        onChangeEnd: (next) {
          setState(() => _draggingMs = null);
          widget.onSeek(next);
        },
      ),
    );
  }
}

class _MusicSearchDialog extends StatefulWidget {
  const _MusicSearchDialog({
    required this.tracks,
    required this.onPriority,
  });

  final List<Track> tracks;
  final String Function(int) onPriority;

  @override
  State<_MusicSearchDialog> createState() => _MusicSearchDialogState();
}

class _MusicSearchDialogState extends State<_MusicSearchDialog> {
  final TextEditingController _controller = TextEditingController();
  String? _priorityMessage;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _controller.text.trim().toLowerCase();
    final results = query.isEmpty
        ? <int>[]
        : List<int>.generate(widget.tracks.length, (index) => index)
            .where((index) =>
                widget.tracks[index].name.toLowerCase().contains(query))
            .toList();

    return AlertDialog(
      backgroundColor: const Color(0xFF252536),
      title: const Text('Pesquisar música'),
      content: SizedBox(
        width: double.maxFinite,
        height: 340,
        child: Column(
          children: [
            TextField(
              controller: _controller,
              autofocus: true,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(
                hintText: 'Digite o nome da música',
                prefixIcon: Icon(Icons.search),
              ),
            ),
            if (_priorityMessage != null) ...[
              const SizedBox(height: 6),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  _priorityMessage!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: lime, fontSize: 11),
                ),
              ),
            ],
            const SizedBox(height: 8),
            Expanded(
              child: results.isEmpty
                  ? Center(
                      child: Text(
                        query.isEmpty
                            ? 'Digite um nome para pesquisar.'
                            : 'Nenhuma música encontrada.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Colors.white54),
                      ),
                    )
                  : ListView.builder(
                      itemCount: results.length,
                      itemBuilder: (context, resultIndex) {
                        final trackIndex = results[resultIndex];
                        final track = widget.tracks[trackIndex];
                        return GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () => Navigator.pop(context, trackIndex),
                          onDoubleTap: () {
                            final message = widget.onPriority(trackIndex);
                            setState(() => _priorityMessage = message);
                          },
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              vertical: 9,
                              horizontal: 4,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    track.name,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: lime,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  track.duration,
                                  style: const TextStyle(
                                    color: Colors.white70,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('CANCELAR'),
        ),
      ],
    );
  }
}

class _LedMarquee extends StatefulWidget {
  const _LedMarquee({required this.text, required this.style});

  final String text;
  final TextStyle style;

  @override
  State<_LedMarquee> createState() => _LedMarqueeState();
}

class _LedMarqueeState extends State<_LedMarquee>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 12),
  );

  @override
  void didUpdateWidget(covariant _LedMarquee oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _controller
        ..stop()
        ..reset();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
        builder: (context, constraints) {
          final painter = TextPainter(
            text: TextSpan(text: widget.text, style: widget.style),
            textDirection: TextDirection.ltr,
            maxLines: 1,
          )..layout();
          final textWidth = painter.width;
          if (textWidth <= constraints.maxWidth) {
            if (_controller.isAnimating) _controller.stop();
            return Align(
              alignment: Alignment.centerLeft,
              child: Text(widget.text, maxLines: 1, style: widget.style),
            );
          }
          final distance = textWidth + 36;
          if (!_controller.isAnimating) _controller.repeat();
          return ClipRect(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) => Transform.translate(
                offset: Offset(-distance * _controller.value, 0),
                child: child,
              ),
              child: SizedBox(
                width: textWidth * 2 + 36,
                child: Row(
                  children: [
                    Text(
                      widget.text,
                      maxLines: 1,
                      softWrap: false,
                      style: widget.style,
                    ),
                    const SizedBox(width: 36),
                    Text(
                      widget.text,
                      maxLines: 1,
                      softWrap: false,
                      style: widget.style,
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      );
}

class _HelpSection extends StatelessWidget {
  const _HelpSection({required this.title, required this.lines});
  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 13),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(
                color: lime,
                fontWeight: FontWeight.w900,
                fontSize: 11,
                letterSpacing: .5,
              ),
            ),
            const SizedBox(height: 5),
            for (final line in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  line,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11,
                    height: 1.3,
                  ),
                ),
              ),
          ],
        ),
      );
}

class RetroFrame extends StatelessWidget {
  const RetroFrame({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [
              Color(0xFF777789),
              Color(0xFF222330),
              Color(0xFF515163),
              Color(0xFF171821),
            ],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          border: Border.all(color: const Color(0xFF9292A0), width: 1.5),
          borderRadius: BorderRadius.circular(5),
          boxShadow: const [
            BoxShadow(color: Colors.black, blurRadius: 7, offset: Offset(1, 2)),
          ],
        ),
        padding: const EdgeInsets.all(3),
        child: Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF292A3B), Color(0xFF1B1C2A)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
            border: Border.all(color: const Color(0xFF090A10), width: 2),
          ),
          child: child,
        ),
      );
}

class RetroTitle extends StatelessWidget {
  const RetroTitle(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
        height: 23,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xFF171824), Color(0xFF444456), Color(0xFF171824)],
          ),
          border: Border(bottom: BorderSide(color: Color(0xFF777789))),
        ),
        child: Row(
          children: [
            const SizedBox(width: 7),
            Expanded(
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFE7E0A1),
                  borderRadius: BorderRadius.circular(4),
                  boxShadow: const [
                    BoxShadow(color: Color(0xFFB8B05D), blurRadius: 3),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Text(
                text,
                style: const TextStyle(
                  color: Color(0xFFF0F0F5),
                  fontWeight: FontWeight.w900,
                  fontSize: 13,
                  letterSpacing: .5,
                ),
              ),
            ),
            Expanded(
              child: Container(
                height: 4,
                decoration: BoxDecoration(
                  color: const Color(0xFFE7E0A1),
                  borderRadius: BorderRadius.circular(4),
                  boxShadow: const [
                    BoxShadow(color: Color(0xFFB8B05D), blurRadius: 3),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 7),
          ],
        ),
      );
}

class MetalButton extends StatelessWidget {
  const MetalButton({
    super.key,
    required this.child,
    required this.onPressed,
    this.width,
    this.height = 34,
  });
  final Widget child;
  final VoidCallback onPressed;
  final double? width;
  final double height;

  @override
  Widget build(BuildContext context) => SizedBox(
        width: width,
        height: height,
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                Color(0xFFF3F5F7),
                Color(0xFF8E9AA8),
                Color(0xFFD9E0E7),
                Color(0xFF68717E),
              ],
            ),
            border: Border.all(color: const Color(0xFF303746), width: 1.4),
            borderRadius: BorderRadius.circular(3),
            boxShadow: const [
              BoxShadow(
                  color: Colors.black54, blurRadius: 2, offset: Offset(1, 2)),
            ],
          ),
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: onPressed,
              child: Center(child: child),
            ),
          ),
        ),
      );
}

class EqualizerWavePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final grid = Paint()
      ..color = const Color(0xFF24302B)
      ..strokeWidth = .4;
    for (double x = 5; x < size.width; x += 8) {
      canvas.drawLine(Offset(x, 2), Offset(x, size.height - 2), grid);
    }
    for (double y = 6; y < size.height; y += 8) {
      canvas.drawLine(Offset(2, y), Offset(size.width - 2, y), grid);
    }
    final wave = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.7
      ..style = PaintingStyle.stroke;
    final path = Path();
    for (double x = 0; x <= size.width; x += 2) {
      final y = size.height * .70 + (x % 17 - 8) * .55 + (x % 9 - 4) * .35;
      if (x == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, wave);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
