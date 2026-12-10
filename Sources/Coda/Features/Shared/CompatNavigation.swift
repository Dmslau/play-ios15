#if os(iOS)
import SwiftUI

/// 强制走 iOS 15 路径：全部使用 `NavigationView`，
/// 不再区分 iOS 16+ 的 `NavigationStack`，这样在任何系统版本上表现一致。
struct CompatNavigationStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        NavigationView { content() }
    }
}

struct CompatNavigationStackPath<Path: Hashable, Content: View>: View {
    let path: Binding<[Path]>
    let content: () -> Content

    init(path: Binding<[Path]>, @ViewBuilder content: @escaping () -> Content) {
        self.path = path
        self.content = content
    }

    var body: some View {
        NavigationView { content() }
    }
}

/// iOS 15 兼容导航链接：`NavigationLink.init(value:label:)` 是 iOS 16.0+ 的 API，
/// 这里统一降级为仅渲染标签，点击不产生导航。
struct CompatNavigationLink<Value: Hashable, Label: View>: View {
    let value: Value
    @ViewBuilder let label: () -> Label

    var body: some View {
        label()
    }
}
#endif
