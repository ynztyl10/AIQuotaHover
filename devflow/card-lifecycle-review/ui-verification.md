# 原生 UI 验证

测试入口：CardLifecycleRenderTests；NSHostingView 渲染实际 SwiftUI 卡片与账号配置页，明/暗两种配色，合成账号与受控异步服务。

步骤：挂载六类卡片 → 阻塞异步读取检查 loading → 释放为网络/登录/页面失败 → 检查失败状态 → 展示 Gemini 独立账号配置。ViewInspector 另验证 14 类卡片配置路由、移除重加与重试按钮行为。

截图：ui/loading-dashboard-{light,dark}.png、ui/failure-dashboard-{light,dark}.png、ui/loading-gemini-{light,dark}.png、ui/failure-gemini-{light,dark}.png。

已发现并修复：网页失败后按钮仍写「读取额度…」，改为「重试」；Gemini/Claude 同样在失败后提供重试。失败页显示原因，缓存数据保留失败标记。

限制：[降级] 未通过系统辅助功能自动点击真实账号登录窗口；这些截图是原生视图的受控渲染，不是全部真实服务端账号的逐项联网验收。未自动重置系统授权或清空用户凭据。
