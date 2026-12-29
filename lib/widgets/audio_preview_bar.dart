import 'package:flutter/material.dart';
import '../services/audio_preview_player.dart';

class AudioPreviewBar extends StatelessWidget {
  final String? fixedPath;
  final String? fixedLabel;
  final bool showClose;

  const AudioPreviewBar({
    super.key,
    this.fixedPath,
    this.fixedLabel,
    this.showClose = true,
  });

  String _formatDuration(Duration d) {
    final totalSeconds = d.inSeconds;
    final minutes = (totalSeconds ~/ 60).toString();
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final player = AudioPreviewPlayer.instance;
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        final isFixedMode = fixedPath != null;
        if (!isFixedMode && !player.hasTrack) {
          return const SizedBox.shrink();
        }

        final activeForFixed = !isFixedMode || player.isCurrent(fixedPath!);
        final playing = activeForFixed && player.isPlaying;
        final loading = activeForFixed && player.isLoading;
        final durationMs = activeForFixed ? player.duration.inMilliseconds : 0;
        final positionMs = activeForFixed
            ? player.position.inMilliseconds.clamp(0, durationMs > 0 ? durationMs : 0)
            : 0;
        final label = isFixedMode
            ? (fixedLabel ?? fixedPath!.split(RegExp(r'[/\\]')).last)
            : (player.currentLabel ?? '');
        final error = activeForFixed ? player.error : null;

        return Material(
          color: Theme.of(context).colorScheme.surfaceContainerHigh,
          elevation: isFixedMode ? 0 : 4,
          borderRadius: isFixedMode ? BorderRadius.circular(12) : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: loading
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Icon(playing ? Icons.pause_circle_filled : Icons.play_circle_filled),
                      iconSize: 32,
                      tooltip: playing ? 'Pause' : 'Play preview',
                      onPressed: loading
                          ? null
                          : () {
                              if (isFixedMode) {
                                player.playOrToggle(fixedPath!, label: fixedLabel);
                              } else if (player.currentPath != null) {
                                player.playOrToggle(
                                  player.currentPath!,
                                  label: player.currentLabel,
                                );
                              }
                            },
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                          ),
                          if (error != null)
                            Text(
                              error,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.redAccent, fontSize: 11),
                            )
                          else
                            Text(
                              durationMs > 0
                                  ? '${_formatDuration(Duration(milliseconds: positionMs))} / ${_formatDuration(Duration(milliseconds: durationMs))}'
                                  : (playing ? 'Playing...' : 'Tap play to preview audio'),
                              style: const TextStyle(color: Colors.grey, fontSize: 11),
                            ),
                        ],
                      ),
                    ),
                    if (showClose && (!isFixedMode || activeForFixed && player.hasTrack))
                      IconButton(
                        icon: const Icon(Icons.close, size: 20),
                        tooltip: 'Stop playback',
                        onPressed: () => player.stop(),
                      ),
                  ],
                ),
                if (activeForFixed && durationMs > 0)
                  SliderTheme(
                    data: SliderTheme.of(context).copyWith(
                      trackHeight: 2.5,
                      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
                    ),
                    child: Slider(
                      value: positionMs.toDouble(),
                      max: durationMs.toDouble(),
                      onChanged: (val) => player.seek(Duration(milliseconds: val.round())),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}
