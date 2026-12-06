# 小遇品牌素材

- `launch.jpg`：用户最新提供的 2026-11-12 2_25PM 启动图，848×1264，保留完整原图及文字，底部不再包含平台说明和版权文字。Android/iOS 共用此 Flutter 素材，iOS 原生 LaunchImage 同步转换为无损 PNG。
- `icon.png`：恢复用户最初提供的不带边框图，裁取中央 (29,29)–(995,995) 区域，缩放为无透明通道的 1024×1024 PNG。主体相对最初版本仅放大约 6%；供原生图标使用，不作为 Flutter 运行时素材打包。

Flutter 启动图恢复 contain 居中，再统一放大 1.06 倍，只裁切两侧少量背景；背景为 #08090D。320×568、360×800、402×874 手机均校验全部文字未被裁切。初始化完成即进入应用，没有人为倒计时。iOS LaunchScreen 使用相同图片及 aspect fit，图片视图宽高为窗口的 1.06 倍且居中，与 Flutter 构图一致。

原生图标使用 Lanczos 缩放：iOS 按 AppIcon.appiconset/Contents.json 的 size×scale 生成；Android mdpi/hdpi/xhdpi/xxhdpi/xxxhdpi 分别为 48/72/96/144/192 像素。adaptive foreground 恢复最初版本的 432×432 满幅图片，只将源图主体轻微放大；最终外形由系统蒙版生成，不预裁切。

Android 12+ 原生启动页受系统 SplashScreen 规范限制，先显示品牌图标，再交给 Flutter 完整启动图。launch_icon 为 1152×1152，原图缩至 768×768 居中，保留系统圆形遮罩的安全空间；旧 Android 使用同一图标居中，不新增原生桥接或插件。

## 光遇 Guangyu 品牌（guangyu-local）

- `guangyu/`：用户提供的光遇 Logo 全套资源（png/svg，见 guangyu/README.txt）。
- 原生图标（iOS AppIcon、Android mipmap、adaptive foreground、Android 12 launch_icon）与 `icon.png` 均由 `guangyu_app_icon_1024.png` 裁去外框（60px 边距）后 Lanczos 缩放生成。
- `launch.jpg`（2026-12-06 起）：由 `guangyu_vertical_720x1280.png` 等比缩至 711×1264 居中，两侧用同图模糊延展补足 848×1264，四周渐隐到 #08090D 以与 App 画布无缝衔接；iOS LaunchImage.png 同步。文字边界 (228,835)–(622,1062)，布局测试已同步。
