/// The name of a SwiftUI view's type, as `String(reflecting:)` writes it, taken apart to find the app's
/// own view in it: `CheckoutForm` in `SwiftUI.VStack<SwiftUI.TupleView<(App.CheckoutForm, SwiftUI.Spacer)>>`.
struct ViewTypeName {
    /// Without its arguments. A tuple has none.
    private var name: [UInt8] = []
    private var arguments: [ViewTypeName] = []

    init(_ text: String) {
        var rest = ArraySlice(text.utf8)
        self.init(from: &rest)
    }

    /// Takes one type off the front: up to the comma or the bracket behind it.
    private init(from text: inout ArraySlice<UInt8>) {
        while let next = text.first, !",>)}".utf8.contains(next) {
            text = text.dropFirst()
            switch next {
            case UInt8(ascii: "<"), UInt8(ascii: "("), UInt8(ascii: "{"):
                arguments = []
                repeat { arguments.append(ViewTypeName(from: &text)) } while text.popFirst() == UInt8(ascii: ",")
            case UInt8(ascii: "-"): // the arrow of a function, whose `>` closes nothing
                text = text.dropFirst()
            case UInt8(ascii: " "), UInt8(ascii: ":"):
                break
            case UInt8(ascii: ".") where name.last == next: // `App.(unknown context at $1dadfdcfc).Name` is private
                break
            default:
                name.append(next)
            }
        }
    }

    /// The app's view in there. `nil` when there is none, and when there are several beside each other:
    /// then none of them is the screen.
    var appView: String? {
        let views = appViews
        return views.count == 1 ? views[0] : nil
    }

    /// The app's views that are beside each other in there, with `nil` for what can be any view.
    private var appViews: [String?] {
        let path = name.split(separator: UInt8(ascii: "."), maxSplits: 1).map { String(decoding: $0, as: UTF8.self) }
        // A tuple, or what iOS 27 has for one: `Pack{App.CheckoutForm, SwiftUI.Spacer}`.
        guard path.count == 2 else { return arguments.flatMap(\.appViews) }
        guard ["Swift", "SwiftUI", "SwiftUICore"].contains(path[0]) else { return [path[1]] }
        if Self.canBeAny.contains(path[1]) { return [nil] }
        // What SwiftUI wraps around a view names that view first, but for these.
        return (Self.namesItsViewSecond.contains(path[1]) ? arguments.dropFirst() : arguments[...]).first?.appViews ?? []
    }

    /// The views of an `if` or a `switch`, of which one shows, or rows, tabs or columns.
    private static let canBeAny: Set = [
        "AnyView", "_ConditionalContent", "ForEach", "List", "NavigationSplitView", "Section", "TabView", "Table",
    ]

    /// After the app's data, what it listens to, a schedule, or a layout. (A page pushed for a value is a
    /// `ParameterizedLazyView<Fight, FightView>` from iOS 17 on, and a window of `WindowGroup(for:)` has a
    /// `PresentedWindowContent<Fight, FightView>`.)
    private static let namesItsViewSecond: Set = [
        "NavigationStack", "ParameterizedLazyView", "PresentedWindowContent", "SubscriptionView", "TimelineView",
        "_VariadicView.Tree",
    ]
}
