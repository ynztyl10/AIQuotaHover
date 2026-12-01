# 原生界面验证

- 工具：AppKit `NSHostingView` + SwiftUI 实际渲染，固定 336 pt 宽，PNG 为 Retina 2×；不激活测试窗口。
- 数据：隔离的临时偏好与合成额度，未访问真实账号或联网；图中的 42% 是示例。
- 页面：添加目录与已添加管理；浅色、深色均渲染并逐张查看。
- 结果：标题为“已添加 (3)”；应用行显示明确“移除”，全局设置保留两个开关；Qoder 未安装、Gemini 待同步、GLM 示例额度分别呈现；按钮未重叠，窄面板中的长标题和介绍按既有策略截断。
- 组件交互：ViewInspector 执行移除／重新添加／Key 编辑收起，配合异步模型回归确认占位卡、凭据保留与迟到结果隔离。
- 截图：`devflow/.artifacts/added-services/ui/{manage,add}-{light,dark}.png`；管理页示例另保存为 `docs/screenshots/05-added-services-management.png`。
- **[降级]** 当前自动化进程的 `AXIsProcessTrusted()` 为 false，因此没有自动点击用户已安装的真实菜单栏应用。已安装固定签名候选并向用户请求一次实机操作验收；该项等待反馈，不能以渲染或结构单测冒充通过。
- 未执行 VoiceOver 朗读验收。移除按钮已有包含应用名的 accessibilityLabel 和稳定标识。
