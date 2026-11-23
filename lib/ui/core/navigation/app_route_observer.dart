import 'package:material_ui/material_ui.dart';

/// 全局路由观察者。
///
/// 用途:页面被新路由覆盖时暂停该页的持续动画(如心跳脉冲)。Flutter 默认**不会**
/// 因为路由被覆盖就停掉 Ticker,主界面在被设置页覆盖后仍以屏幕刷新率重绘,
/// 实测在 120Hz 机型上白耗约 40% 单核。配合 [RouteAware] 的
/// `didPushNext` / `didPopNext` 可以精确地在被覆盖时停、回来时续。
// 用 dynamic 泛型:首页(initialRoute / home)生成的路由是 ModalRoute<dynamic>,
// 若写成 ModalRoute<void> 会匹配不到,订阅静默失效。
final RouteObserver<ModalRoute<dynamic>> appRouteObserver =
    RouteObserver<ModalRoute<dynamic>>();
