import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../features/discover/discover_page.dart';
import '../features/home/home_page.dart';
import '../features/search/search_page.dart';
import '../features/settings/settings_page.dart';
import '../features/shell/home_shell.dart';

/// 路由表（v2）。
///
/// 底部只有首页与搜索两个分支，各自保留导航栈与滚动位置。
/// 设置不再占 Tab，改为从抽屉推入的普通路由。
final routerProvider = Provider<GoRouter>((Ref ref) {
  return GoRouter(
    // 默认首页。允许用 `--dart-define=HAZE_INITIAL_ROUTE=/discover` 直接落到某个分支，
    // 纯粹为了方便在真机上截图核对某个页面，不影响正式包。
    initialLocation: const String.fromEnvironment(
      'HAZE_INITIAL_ROUTE',
      defaultValue: '/home',
    ),
    routes: <RouteBase>[
      GoRoute(
        path: '/settings',
        builder: (BuildContext context, GoRouterState state) => const SettingsPage(),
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
                path: '/discover',
                builder: (BuildContext context, GoRouterState state) => const DiscoverPage(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: '/search',
                builder: (BuildContext context, GoRouterState state) => const SearchPage(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
});
