import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/discover/discover_page.dart';
import '../features/home/home_page.dart';
import '../features/library/library_page.dart';
import '../features/search/search_page.dart';
import '../features/settings/settings_page.dart';
import '../features/shell/home_shell.dart';

/// 路由表（v3，2026-12-24 全面重构）。
///
/// 底部四栏：首页 / 资料库 / 发现 / 我的，各自保留导航栈与滚动位置。
/// 搜索不再占 Tab，从各一级页顶部搜索胶囊推入；设置收进「我的」，
/// /settings 保留为别名（深链/截图）。播放页仍由 openPlayer 推到
/// 根栈全屏，不进分支。
/// 根 Navigator 键：外部打开（打开方式）时要从 App 层把播放页
/// 推到根栈上，不依赖某个页面自己的 context。
final rootNavigatorKey = GlobalKey<NavigatorState>();

final routerProvider = Provider<GoRouter>((Ref ref) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    // 默认首页。允许用 `--dart-define=HAZE_INITIAL_ROUTE=/discover` 直接落到某个分支，
    // 纯粹为了方便在真机上截图核对某个页面，不影响正式包。
    initialLocation: const String.fromEnvironment('HAZE_INITIAL_ROUTE', defaultValue: '/home'),
    routes: <RouteBase>[
      GoRoute(
        path: '/settings',
        builder: (BuildContext context, GoRouterState state) => const SettingsPage(),
      ),
      GoRoute(
        path: '/search',
        builder: (BuildContext context, GoRouterState state) => const SearchPage(),
      ),
      StatefulShellRoute.indexedStack(
        builder: (BuildContext context, GoRouterState state, StatefulNavigationShell shell) {
          return HomeShell(navigationShell: shell);
        },
        branches: <StatefulShellBranch>[
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/home',
                builder: (BuildContext context, GoRouterState state) => const HomePage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/library',
                builder: (BuildContext context, GoRouterState state) => const LibraryPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/discover',
                builder: (BuildContext context, GoRouterState state) => const DiscoverPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/me',
                builder: (BuildContext context, GoRouterState state) =>
                    const SettingsPage(embedded: true),
              ),
            ],
          ),
        ],
      ),
    ],
  );
});
