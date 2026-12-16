import SwiftUI

// 换页时的入场：新页面淡入、轻轻上移；“减弱动态效果”时不动。
// 只动整页的透明度和位移。试过让页面里的卡片按先后依次入场（每张卡片各自淡入上移），
// 但几十张玻璃卡片各自带着动画时，SwiftUI 为了画过渡临时多要了六七十 MB 内存（换页的峰值 151 → 214～243 MB），
// 整页一起动则和不动一样（实测 148～151 MB），所以只留整页的入场。

extension View {
    /// 换页入场：key 变了就当成新的一页，重新入场
    func pageEntrance<Key: Hashable>(_ key: Key) -> some View {
        PageEntranceHost(content: self).id(key)
    }
}

private struct PageEntranceHost<Content: View>: View {
    let content: Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    var body: some View {
        let still = reduceMotion || shown
        content
            .opacity(still ? 1 : 0)
            .offset(y: still ? 0 : 10)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(Motion.pageIn) { shown = true }
            }
    }
}
