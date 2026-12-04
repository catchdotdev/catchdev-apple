import XCTest
@testable import CatchDev

/// How the app's view is found in the name of a type. The names are as iOS writes them: real views are
/// asked on a simulator, in `SwiftUIScreenTests`.
final class ViewTypeNameTests: XCTestCase {
    private func assertView(_ view: String?, in type: String, line: UInt = #line) {
        XCTAssertEqual(ViewTypeName(type).appView, view, type, line: line)
    }

    func testItIsTheFirstTypeThatIsNotSwiftUIs() {
        assertView("HomeView", in: "App.HomeView")
        assertView("HomeView", in: "SwiftUI.ModifiedContent<SwiftUI.LazyView<App.HomeView>, SwiftUI.RootModifier>")
        assertView("HomeView", in: "SwiftUI.ModifiedContent<App.HomeView, SwiftUI._BackgroundModifier<App.Pattern>>")
        assertView("Themed", in: "App.Themed<App.HomeView>")
        assertView("Map", in: "_MapKit_SwiftUI.Map<_MapKit_SwiftUI.EmptyMapContent>")
        assertView(nil, in: "SwiftUI.Text")
        assertView(nil, in: "SwiftUI.Button<SwiftUI.Text>")
        assertView(nil, in: "SwiftUI.AnyView")
    }

    func testAPrivateOrNestedTypeIsCalledByItsOwnName() {
        assertView("HomeView", in: "App.(unknown context at $1dadfdcfc).HomeView")
        assertView("HomeView", in: "App.(unknown context at $1).(unknown context at $2).HomeView")
        assertView("Shop.Checkout.Form", in: "App.Shop.Checkout.Form")
        assertView("Picker.Row", in: "App.Picker<Swift.Array<Swift.Int>>.Row")
        assertView("Theme.Card", in: "(extension in App):Library.Theme.Card")
        assertView("HomeView", in: "SwiftUI.(unknown context at $1c2e).Wrapper<App.HomeView, SwiftUI.Text>")
    }

    func testOfSeveralBesideEachOtherNoneIsTheScreen() {
        assertView(nil, in: "SwiftUI.VStack<SwiftUI.TupleView<(App.Handle, App.CheckoutForm)>>")
        assertView("CheckoutForm", in: "SwiftUI.VStack<SwiftUI.TupleView<(App.CheckoutForm, SwiftUI.Spacer)>>")
        assertView("CheckoutForm", in: "SwiftUI.ZStack<SwiftUI.TupleView<(SwiftUI.Color, App.CheckoutForm)>>")
        assertView(nil, in: "SwiftUI.VStack<SwiftUI.TupleView<(SwiftUI.HStack<SwiftUI.TupleView<(App.Close, SwiftUI.Spacer)>>, App.CheckoutForm)>>")
        assertView("CheckoutForm", in: "SwiftUI.VStack<SwiftUI.TupleView<(SwiftUI.HStack<SwiftUI.TupleView<(SwiftUI.Text, SwiftUI.Spacer)>>, App.CheckoutForm)>>")
        // As an app writes it that needs iOS 27.
        assertView(nil, in: "SwiftUI.VStack<SwiftUI.TupleContent<Pack{App.Handle, App.CheckoutForm}>>")
        assertView("CheckoutForm", in: "SwiftUI.VStack<SwiftUI.TupleContent<Pack{App.CheckoutForm, SwiftUI.Spacer}>>")
        assertView(nil, in: "SwiftUI.VStack<SwiftUI.TupleContent<Pack{}>>")
        // Beside one that can be any view, the other isn't the only one.
        assertView(nil, in: "SwiftUI.VStack<SwiftUI.TupleView<(App.Handle, SwiftUI.AnyView)>>")
        assertView(nil, in: "SwiftUI.VStack<SwiftUI.TupleView<(App.Handle, SwiftUI.List<Swift.Never, SwiftUI.Text>)>>")
    }

    /// The view is the second argument of some types: after the app's data, or what it listens to.
    func testTheAppsDataIsNotItsView() {
        assertView("FightView", in: "SwiftUI.ParameterizedLazyView<App.Fight, App.FightView>")
        assertView("FightView", in: "SwiftUI.ParameterizedLazyView<App.Tagged<App.Fight, Foundation.UUID>, App.FightView>")
        assertView("FightView", in: "SwiftUI.ParameterizedLazyView<Swift.Dictionary<Swift.String, Swift.Int>, SwiftUI.ModifiedContent<App.FightView, SwiftUI._PaddingLayout>>")
        assertView("FightWindow", in: "SwiftUI.ModifiedContent<SwiftUI.LazyView<SwiftUI.PresentedWindowContent<Foundation.UUID, SwiftUI.ModifiedContent<App.FightWindow, SwiftUI._AppearanceActionModifier>>>, SwiftUI.RootModifier>")
        assertView("RoundClock", in: "SwiftUI.TimelineView<App.EveryRound, App.RoundClock>")
        assertView("HomeView", in: "SwiftUI.NavigationStack<Swift.Array<App.Route>, App.HomeView>")
        assertView("HomeView", in: "SwiftUI.SubscriptionView<(extension in Foundation):__C.NSNotificationCenter.Publisher, App.HomeView>")
        assertView("HomeView", in: "SwiftUI._VariadicView.Tree<SwiftUI._LayoutRoot<App.FlowLayout>, App.HomeView>")
        assertView(nil, in: "SwiftUI.List<App.Fight.ID, SwiftUI.ForEach<Swift.Array<App.Fight>, App.Fight.ID, App.FightRow>>")
        assertView(nil, in: "SwiftUI.TabView<App.Tab, App.HomeView>")
        assertView(nil, in: "SwiftUI.Form<SwiftUI.Section<App.Header, SwiftUI.Text, SwiftUI.EmptyView>>")
        assertView(nil, in: "SwiftUI._ConditionalContent<App.HomeView, App.SignInView>")
    }

    func testTheArrowOfAFunctionIsNoBracket() {
        assertView(nil, in: "SwiftUI.VStack<SwiftUI.TupleView<(App.Asks<(Swift.Int) -> Swift.Bool>, App.CheckoutForm)>>")
        assertView("Asks", in: "SwiftUI.VStack<SwiftUI.TupleView<(App.Asks<(Swift.Int, Swift.Int) async throws -> ()>, SwiftUI.Spacer)>>")
    }

    /// It is a text for people, which nobody promises to keep as it is: whatever comes, it says
    /// something or nothing.
    func testAnyTextWillDo() {
        let whole = "SwiftUI.VStack<SwiftUI.TupleView<(App.(unknown context at $1).Asks<(Swift.Int) -> ()>, SwiftUI.TupleContent<Pack{App.Form}>)>>"
        for length in 0...whole.count {
            _ = ViewTypeName(String(whole.prefix(length))).appView
            _ = ViewTypeName(String(whole.suffix(length))).appView
        }
        for text in ["", " ", "<", ">", "((((", "))))", "-", "SwiftUI.VStack<-", "SwiftUI.", ".", "..", "{,}", "<<too complex>>", "SwiftUI.ParameterizedLazyView"] {
            assertView(nil, in: text)
        }
    }
}
