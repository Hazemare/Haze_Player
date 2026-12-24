import 'dart:async';

import 'package:material_ui/material_ui.dart';

/// 启动打点：真机黑屏时 logcat 里能看到卡在哪一步。
void bootLog(String step) => debugPrint('[boot] $step');

/// 跑一步初始化：超时/抛错只降级不阻塞，返回是否成功。
Future<bool> runBootStep(
  String name,
  FutureOr<void> Function() step, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  bootLog('$name 开始');
  try {
    await Future<void>.sync(step).timeout(timeout);
    bootLog('$name 完成');
    return true;
  } catch (e) {
    bootLog('$name 失败/超时，降级继续：$e');
    return false;
  }
}

/// 可见启动页：首帧先出这个，初始化在首帧后跑。
/// 初始化挂起时用户看到的是启动页而不是黑屏；失败有错误页+重试。
class HazeBootstrap extends StatefulWidget {
  const HazeBootstrap({super.key, required this.initializer});

  /// 完成初始化后返回真正的 App widget；抛错则显示错误页。
  final Future<Widget> Function() initializer;

  @override
  State<HazeBootstrap> createState() => _HazeBootstrapState();
}

class _HazeBootstrapState extends State<HazeBootstrap> {
  Widget? _app;
  Object? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  Future<void> _start() async {
    bootLog('首帧已出，开始初始化');
    try {
      final Widget app = await widget.initializer();
      bootLog('初始化完成，进入主界面');
      if (mounted) setState(() => _app = app);
    } catch (e, st) {
      bootLog('初始化失败：$e\n$st');
      if (mounted) setState(() => _error = e);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_app != null) return _app!;
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        body: Center(
          child: _error == null
              ? const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Text('Haze', style: TextStyle(fontSize: 32)),
                    SizedBox(height: 16),
                    CircularProgressIndicator(),
                  ],
                )
              : Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Text('启动失败', style: TextStyle(fontSize: 20)),
                      const SizedBox(height: 12),
                      Text('$_error', textAlign: TextAlign.center),
                      const SizedBox(height: 16),
                      FilledButton(
                        onPressed: () {
                          setState(() => _error = null);
                          _start();
                        },
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}

/// 可见错误兜底：build 出错不再是无信息黑/灰屏。
Widget hazeErrorWidget(FlutterErrorDetails details) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text('界面出错：${details.exception}',
              textAlign: TextAlign.center),
        ),
      ),
    ),
  );
}
