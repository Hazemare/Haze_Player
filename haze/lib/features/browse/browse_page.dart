import 'package:material_ui/material_ui.dart';

import '../../design/components.dart';
import '../../design/haze_colors.dart';

class BrowsePage extends StatelessWidget {
  const BrowsePage({super.key});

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
                title: '浏览',
                subtitle: '本地文件夹与网络存储',
                actions: <Widget>[
                  HazeCircleButton(icon: Icons.add_rounded, onTap: () {}),
                ],
              ),
            ),
            const SliverFillRemaining(
              hasScrollBody: false,
              child: HazeEmptyState(
                icon: Icons.folder_open_outlined,
                title: '还没有添加来源',
                description: '添加本地文件夹，或连接 WebDAV、SMB、DLNA 与 HTTP 目录。',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
