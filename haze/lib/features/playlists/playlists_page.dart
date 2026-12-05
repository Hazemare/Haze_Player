import 'package:material_ui/material_ui.dart';

import '../../design/components.dart';
import '../../design/haze_colors.dart';

class PlaylistsPage extends StatelessWidget {
  const PlaylistsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            SliverToBoxAdapter(
              child: HazeLargeTitle(
                title: '播放列表',
                actions: <Widget>[
                  HazeCircleButton(icon: Icons.add_rounded, onTap: () {}),
                ],
              ),
            ),
            const SliverFillRemaining(
              hasScrollBody: false,
              child: HazeEmptyState(
                icon: Icons.queue_music_outlined,
                title: '还没有播放列表',
                description: '播放列表之间互相独立，可以把视频和音乐混在一起，按自己的方式排队。',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
