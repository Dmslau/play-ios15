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

    init(path: Binding<[Path]>, @ViewBuilder content: @escaping () -> Content) {
        self.path = path
        self.content = content
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationStack(path: path) { content() }
        } else {
            NavigationView { content() }
        }
    }
}

/// iOS 15 兼容导航链接。
///
/// `NavigationLink.init(value:label:)` 是 iOS 16.0+ 的 API，且依赖
/// `navigationDestination(for:)` 来解析目的地。在 iOS 15 上退化为仅渲染标签，
/// 点击不产生导航（`navigationDestination` 在 iOS 15 上不可用，属于可接受降级）。
struct CompatNavigationLink<Value: Hashable, Label: View>: View {
    let value: Value
    @ViewBuilder let label: () -> Label

    var body: some View {
        if #available(iOS 16.0, *) {
            NavigationLink(value: value, label: label)
        } else {
            label()
        }
    }
}
#endif
