#if os(iOS)
import SwiftUI

/// iOS 15 兼容导航容器。
///
/// `NavigationStack` / `NavigationStack(path:)` 是 iOS 16.0+ 的 API。部署目标定为 iOS 15 时，
/// 裸用会导致编译失败。本容器在 iOS 16+ 上使用 `NavigationStack`，在 iOS 15 上退化为
/// `NavigationView`（不保留 push 路径，仅渲染根内容），使应用能在 iOS 15 上编译并启动，
/// 导航相关功能在 iOS 15 上不可用，属于可接受的降级。

struct CompatNavigationStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack { content() }
        } else {
            NavigationView { content() }
        }
    }
}

struct CompatNavigationStackPath<Path: Hashable, Content: View>: View {
    let path: Binding<[Path]>
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(path: path) { content() }
        } else {
            NavigationView { content() }
        }
    }
}
#endif
