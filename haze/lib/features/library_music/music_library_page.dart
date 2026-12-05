import 'package:material_ui/material_ui.dart';

import '../../design/components.dart';
import '../../design/haze_colors.dart';

class MusicLibraryPage extends StatelessWidget {
  const MusicLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            const SliverToBoxAdapter(child: HazeLargeTitle(title: '音乐')),
            SliverFillRemaining(
              hasScrollBody: false,
              child: HazeEmptyState(
                icon: Icons.library_music_outlined,
                title: '还没有音乐',
                description: '扫描一个包含音频的文件夹，会按专辑与艺术家自动归类。',
                action: HazePrimaryButton(
                  label: '扫描文件夹',
                  icon: Icons.add_rounded,
                  onTap: () {},
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
