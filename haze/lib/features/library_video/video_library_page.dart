import 'package:material_ui/material_ui.dart';

import '../../design/components.dart';
import '../../design/haze_colors.dart';

class VideoLibraryPage extends StatelessWidget {
  const VideoLibraryPage({super.key});

  @override
  Widget build(BuildContext context) {
    final haze = HazeColors.of(context);
    return Scaffold(
      backgroundColor: haze.background,
      body: SafeArea(
        bottom: false,
        child: CustomScrollView(
          slivers: <Widget>[
            const SliverToBoxAdapter(child: HazeLargeTitle(title: '视频')),
            SliverFillRemaining(
              hasScrollBody: false,
              child: HazeEmptyState(
                icon: Icons.video_library_outlined,
                title: '还没有视频',
                description: '选择一个文件夹，Haze 会自动识别里面的视频并收进这里。',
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
