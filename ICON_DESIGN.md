# VoiceInput 图标设计文档

本文档介绍了 VoiceInput 应用的图标设计系统和使用指南。

## 📁 资源结构

所有图标资源位于 `VoiceInput/Assets.xcassets` 目录中:

```
Assets.xcassets/
├── AppIcon.appiconset/          # 应用图标 (PNG, 多尺寸)
├── StatusBarIcon.imageset/       # 状态栏图标 (空闲状态)
├── StatusBarIconRecording.imageset/  # 状态栏图标 (录音状态)
├── ASRIcon.imageset/            # ASR 设置区图标
├── LLMIcon.imageset/            # LLM 设置区图标
├── DictionaryIcon.imageset/     # 词典设置区图标
├── TestIcon.imageset/           # 测试连接按钮图标
├── ClearIcon.imageset/          # 清除按钮图标
├── AddIcon.imageset/            # 添加按钮图标
├── RemoveIcon.imageset/         # 删除按钮图标
├── RecordingIndicator.imageset/ # 录音状态指示器
├── ProcessingIndicator.imageset/# 处理中指示器
├── SuccessIndicator.imageset/   # 成功指示器
└── ErrorIndicator.imageset/     # 错误指示器
```

## 🎨 设计规范

### 配色方案

- **主题色**: 蓝紫渐变 (#7AB6FF → #9A73FF)
- **强调色**: 橙色系 (#FFB366 → #FF9A66)
- **成功色**: 绿色 (#4CAF50)
- **错误色**: 红色 (#F44336)
- **录音色**: 红色脉冲 (#FF4444)

### 图标尺寸

- **应用图标**: 16×16 至 1024×1024 (10种尺寸)
- **状态栏图标**: 模板图标,自适应系统主题
- **设置区图标**: 28×28 pt
- **按钮图标**: 12-14 pt
- **状态指示器**: 16×16 pt

### SVG 规范

所有 UI 图标使用 SVG 格式以确保:
- ✅ 矢量可伸缩性
- ✅ Retina 显示器完美支持
- ✅ 小文件体积
- ✅ 易于维护和修改

## 🔧 使用指南

### 1. 应用图标

应用图标使用 PNG 格式,在 `AppIcon.appiconset` 中包含所有必需的尺寸。

**Xcode 配置:**
```swift
// 在项目设置中指定 AppIcon
Target → General → App Icons and Launch Images
→ App Icons Source: AppIcon
```

### 2. 状态栏图标

状态栏图标有两种状态:空闲和录音。

**代码示例 (AppDelegate.swift):**
```swift
// 设置空闲状态图标
if let icon = NSImage(named: "StatusBarIcon") {
    icon.isTemplate = true
    statusBarButton.image = icon
}

// 切换到录音状态
if let icon = NSImage(named: "StatusBarIconRecording") {
    icon.isTemplate = true
    statusBarButton.image = icon
}
```

### 3. 设置区图标

在设置窗口的各个区块标题旁显示图标。

**代码示例 (SettingsWindowController.swift):**
```swift
private func layoutSectionHeader(
    in view: NSView,
    y: CGFloat,
    title: String,
    hint: String,
    iconName: String? = nil
) -> CGFloat {
    if let iconName = iconName, let icon = NSImage(named: iconName) {
        let iconView = NSImageView(frame: NSRect(x: padding, y: curY - 4, width: 28, height: 28))
        iconView.image = icon
        iconView.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(iconView)
    }
    // ...
}

// 使用
layoutSectionHeader(in: contentView, y: y, title: "语音识别 (ASR)",
                   hint: "配置云端语音识别服务", iconName: "ASRIcon")
```

### 4. 按钮图标

为按钮添加图标以提升可识别性。

**代码示例:**
```swift
let testButton = NSButton(title: " 测试连接", target: self, action: #selector(test))
if let icon = NSImage(named: "TestIcon") {
    icon.size = NSSize(width: 14, height: 14)
    testButton.image = icon
    testButton.imagePosition = .imageLeading
}
```

### 5. 状态指示器

用于显示异步操作的状态(处理中/成功/失败)。

**代码示例:**
```swift
// 显示处理中
statusIndicator.image = NSImage(named: "ProcessingIndicator")
statusIndicator.isHidden = false

// 显示成功
statusIndicator.image = NSImage(named: "SuccessIndicator")

// 显示错误
statusIndicator.image = NSImage(named: "ErrorIndicator")
```

## 📐 图标设计细节

### 应用图标 (AppIcon)
- **设计元素**: 麦克风 + 声波纹理
- **背景**: 蓝紫渐变圆形
- **风格**: 现代扁平化 + 微立体效果
- **识别度**: 清晰传达"语音输入"概念

### 状态栏图标 (StatusBarIcon)
- **设计**: 简化的麦克风轮廓
- **模式**: 模板图标(自动适配暗色/亮色模式)
- **录音状态**: 添加发光效果和外扩声波

### 设置区图标

**ASR 图标:**
- 麦克风 + 双层声波
- 传达"声音接收"和"云端处理"

**LLM 图标:**
- 神经网络节点 + 连接线
- 星光特效象征 AI 智能

**词典图标:**
- 书本 + 替换箭头
- 书签装饰增加细节

### 按钮图标

**测试图标 (TestIcon):**
- 插头 + 信号波
- 表示"连接测试"

**清除图标 (ClearIcon):**
- 垃圾桶 + 分隔线
- 经典删除操作符号

**添加图标 (AddIcon):**
- 圆形 + 加号
- 积极的视觉反馈

**删除图标 (RemoveIcon):**
- 圆形 + 减号
- 与添加图标保持一致性

### 状态指示器

**录音指示器 (RecordingIndicator):**
- 红色脉冲圆点
- CSS 动画:扩大/缩小循环

**处理指示器 (ProcessingIndicator):**
- 旋转的圆弧加载器
- 模板图标可着色

**成功指示器 (SuccessIndicator):**
- 绿色圆 + 白色对勾
- 清晰的完成信号

**错误指示器 (ErrorIndicator):**
- 红色圆 + 白色叉号
- 醒目的警示效果

## 🎯 设计原则

1. **一致性**: 所有图标遵循统一的视觉语言
2. **可识别性**: 每个图标清晰传达其功能
3. **可伸缩性**: SVG 格式确保任意尺寸下清晰显示
4. **可访问性**: 模板图标支持系统主题,高对比度
5. **性能**: 优化的 SVG 确保快速加载

## 🔄 修改图标

如需修改现有图标:

1. 编辑对应的 `.svg` 文件
2. 保持 `viewBox` 尺寸不变
3. 使用 `currentColor` 实现可着色的模板图标
4. 测试在暗色/亮色模式下的显示效果
5. 确保导出时保留矢量特性

## 📝 最佳实践

### ✅ 推荐

- 使用 SVG 作为 UI 图标格式
- 为状态栏图标设置 `isTemplate = true`
- 按钮图标使用 `.imageLeading` 位置
- 状态指示器放置在文字左侧
- 图标与文字保持适当间距(4-8 pt)

### ❌ 避免

- 不要在 SVG 中硬编码颜色(除非有特殊需求)
- 不要使用过于复杂的路径(影响性能)
- 不要混用不同的设计风格
- 不要忽略图标的可访问性描述

## 🚀 未来改进

- [ ] 支持自定义主题色
- [ ] 添加动画版本的状态指示器(Lottie)
- [ ] 创建不同风格的图标集(极简/插画)
- [ ] 添加快捷键图标
- [ ] 设计欢迎页面插图

---

**设计日期**: 2026-03-31
**设计者**: Claude Sonnet 4.5
**维护者**: VoiceInput Team
