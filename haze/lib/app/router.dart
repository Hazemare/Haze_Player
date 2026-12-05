import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/browse/browse_page.dart';
import '../features/library_music/music_library_page.dart';
import '../features/library_video/video_library_page.dart';
import '../features/playlists/playlists_page.dart';
import '../features/settings/settings_page.dart';
import '../features/shell/home_shell.dart';

/// 路由表。
///
/// 用 [StatefulShellRoute.indexedStack] 让五个 Tab 各自保留自己的导航栈与滚动位置
/// ——这是播放器类 App 的基本要求，从设置页回到视频库不应该丢失位置。
final routerProvider = Provider<GoRouter>((Ref ref) {
  return GoRouter(
    initialLocation: '/video',
    routes: <RouteBase>[
      StatefulShellRoute.indexedStack(
        builder: (BuildContext context, GoRouterState state, StatefulNavigationShell shell) {
          return HomeShell(navigationShell: shell);
        },
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/video',
                builder: (BuildContext context, GoRouterState state) => const VideoLibraryPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/music',
                builder: (BuildContext context, GoRouterState state) => const MusicLibraryPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/playlists',
                builder: (BuildContext context, GoRouterState state) => const PlaylistsPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/browse',
                builder: (BuildContext context, GoRouterState state) => const BrowsePage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/settings',
                builder: (BuildContext context, GoRouterState state) => const SettingsPage(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
});
