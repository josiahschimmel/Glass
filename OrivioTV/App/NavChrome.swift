import SwiftUI

/// The current time, updated each minute.
struct ClockText: View {
    var body: some View {
        TimelineView(.everyMinute) { ctx in
            Text(DateParsing.shortTime.string(from: ctx.date))
                .font(.system(size: 22))
                .foregroundStyle(Palette.textSecondary)
        }
    }
}

// MARK: - A. Apple TV sidebar panel

/// The floating glass panel: x 40 / y 40, 340 wide, radius 40. Focused rows
/// are a near-white rounded rectangle; the current tab a light glass one.
struct SidebarPanel: View {
    let tabs: [AppTab]
    let current: AppTab
    var navFocus: FocusState<NavFocus?>.Binding
    let select: (AppTab) -> Void
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            SidebarHeaderLabel()
                .padding(.bottom, 22)
            ForEach(tabs) { tab in
                Button { select(tab) } label: { SidebarItemLabel(tab: tab) }
                    .buttonStyle(SidebarRowStyle(selected: tab == current))
                    .focused(navFocus, equals: .tab(tab))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.top, 14)
        .frame(width: 340)
        .frame(maxHeight: .infinity, alignment: .top)
        .background { SidebarGlass() }
        .onExitCommand { close() }
    }
}

/// The nav chrome's glass. Plain Liquid Glass reads almost clear on a real TV
/// over bright art, so a dark base sits over the blur (and stands in for it
/// on boxes without live blur), with the TV app's soft multi-colour tint.
struct NavGlass<S: InsettableShape>: View {
    let shape: S
    var tinted = true

    var body: some View {
        ZStack {
            if PerformanceProfile.allowsLiveBlur {
                if #available(tvOS 26.0, *) {
                    Color.clear.glassEffect(.regular, in: shape)
                } else {
                    shape.fill(.regularMaterial)
                }
                shape.fill(Palette.navBase.opacity(0.62))
            } else {
                shape.fill(Palette.navBase.opacity(0.94))
            }
            if tinted {
                shape.fill(LinearGradient(
                    stops: [.init(color: Color.hex("#7A86B8").opacity(0.22), location: 0),
                            .init(color: Color.hex("#6FA7B5").opacity(0.16), location: 0.45),
                            .init(color: Color.hex("#C9B98A").opacity(0.10), location: 0.62),
                            .init(color: Color.hex("#4F8FD6").opacity(0.24), location: 1)],
                    startPoint: .top, endPoint: .bottom))
            }
            shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.35), radius: PerformanceProfile.isConstrained ? 10 : 30, x: 8, y: 0)
        .allowsHitTesting(false)
    }
}

/// The side panel's (sidebar and rail) glass: a dark base (over the system blur
/// where the box can afford it) with the TV app's soft multi-colour tint. Mostly
/// opaque, open or closed, so the tabs read over bright art.
struct SidebarGlass<S: InsettableShape>: View {
    var shape: S

    var body: some View {
        ZStack {
            if PerformanceProfile.allowsLiveBlur {
                GlassSurface(shape: shape)
                shape.fill(Palette.navBase.opacity(0.9))
            } else {
                shape.fill(Palette.navBase.opacity(0.97))
            }
            shape.fill(LinearGradient(
                stops: [.init(color: Color.hex("#7A86B8").opacity(0.20), location: 0),
                        .init(color: Color.hex("#6FA7B5").opacity(0.14), location: 0.45),
                        .init(color: Color.hex("#C9B98A").opacity(0.08), location: 0.62),
                        .init(color: Color.hex("#4F8FD6").opacity(0.20), location: 1)],
                startPoint: .top, endPoint: .bottom))
            shape.strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.3), radius: PerformanceProfile.isConstrained ? 10 : 30, x: 8, y: 0)
        .allowsHitTesting(false)
    }
}

extension SidebarGlass where S == RoundedRectangle {
    init() { self.init(shape: RoundedRectangle(cornerRadius: 40, style: .continuous)) }
}

/// "Glass" and the clock. Not focusable: there is one hidden profile and
/// nothing to switch to.
struct SidebarHeaderLabel: View {
    var body: some View {
        HStack(spacing: 14) {
            Text("Glass").font(.system(size: 23, weight: .semibold)).foregroundStyle(.white)
            Spacer(minLength: 6)
            ClockText()
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 64)
        .allowsHitTesting(false)
    }
}

/// 34 pt icon circle + 23 pt semibold label.
struct SidebarItemLabel: View {
    let tab: AppTab
    @Environment(\.rowFocused) private var focused

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: tab.systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.black.opacity(focused ? 0.78 : 0.42)))
            Text(tab.title).font(.system(size: 23, weight: .semibold)).lineLimit(1)
        }
    }
}

/// Sidebar rows: rounded rectangle (radius 16). Focused = near-white fill,
/// dark ink, a slight lift; current tab = light glass.
struct SidebarRowStyle: ButtonStyle {
    var selected: Bool
    var height: CGFloat = 58

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, selected: selected, height: height)
    }

    private struct Chrome: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let selected: Bool
        let height: CGFloat

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Palette.focusInk : .white.opacity(0.92))
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
                .background {
                    let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                    if focused {
                        shape.fill(Color.white.opacity(0.9))
                            .shadow(color: .black.opacity(PerformanceProfile.isConstrained ? 0 : 0.25),
                                    radius: PerformanceProfile.isConstrained ? 0 : 14, y: 6)
                    } else if selected {
                        shape.fill(Color.white.opacity(0.22))
                    }
                }
                .scaleEffect(focused ? (configuration.isPressed ? 1.0 : 1.04) : 1)
                .animation(Motion.focus, value: focused)
                .environment(\.rowFocused, focused)
        }
    }
}

// MARK: - B. Side rail

/// One set of buttons that only changes shape: a capsule of icons, expanding
/// into the sidebar panel when focus enters. The buttons are never swapped
/// for others — replacing the view that holds focus left the remote stuck
/// on a rail that never expanded.
struct SideRail: View {
    let tabs: [AppTab]
    let expanded: Bool
    var navFocus: FocusState<NavFocus?>.Binding
    let suppressed: Bool
    @ObservedObject var gate: NavGate
    /// Auto-hide: closed and not on its way open — invisible and unfocusable.
    var hidden = false
    let select: (AppTab) -> Void
    let close: () -> Void
    @EnvironmentObject private var router: Router

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.opacity(expanded ? 0.3 : 0).ignoresSafeArea().allowsHitTesting(false)
            column
                .opacity(hidden ? 0 : 1)
                .disabled(suppressed || hidden || gate.held || gate.blocked)
        }
        .animation(Motion.sidebar, value: expanded)
        .animation(Motion.sidebar, value: hidden)
        .onExitCommand { close() }
    }

    static let rowHeight: CGFloat = 60
    static let rowSpacing: CGFloat = 8
    private var tabsHeight: CGFloat {
        CGFloat(tabs.count) * Self.rowHeight + CGFloat(max(0, tabs.count - 1)) * Self.rowSpacing
    }
    private var width: CGFloat { expanded ? 340 : 84 }

    /// The tabs never move: they stay centred at the same spot, and the panel
    /// grows around them — wider for the labels, full height with the header
    /// at its top.
    private var column: some View {
        ZStack(alignment: .topLeading) {
            SidebarGlass(shape: RoundedRectangle(cornerRadius: expanded ? 40 : 42, style: .continuous))
                .frame(width: width, height: expanded ? 1000 : tabsHeight + 28)
                .frame(maxHeight: .infinity)
            SidebarHeaderLabel()
                .frame(width: 316, alignment: .leading)
                .padding(.leading, 12)
                .padding(.top, 54)
                .opacity(expanded ? 1 : 0)
                .disabled(!expanded)
            VStack(alignment: .leading, spacing: Self.rowSpacing) {
                ForEach(tabs) { tab in
                    Button { select(tab) } label: { RailRowLabel(tab: tab, expanded: expanded) }
                        .buttonStyle(RailRowStyle(selected: tab == router.tab, expanded: expanded))
                        .focused(navFocus, equals: .tab(tab))
                }
            }
            .padding(.horizontal, 12)
            .frame(width: width, alignment: .leading)
            .frame(maxHeight: .infinity)
        }
        .frame(width: width, alignment: .leading)
        .padding(.leading, 28)
        .focusSection()
        // Entering the rail lands on the current tab, never the nearest icon.
        .defaultFocus(navFocus, .tab(router.tab), priority: .userInitiated)
    }
}

/// A rail row: the icon alone (collapsed) or icon + label (expanded).
struct RailRowLabel: View {
    let tab: AppTab
    let expanded: Bool
    @Environment(\.rowFocused) private var focused

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: tab.systemImage)
                .font(.system(size: expanded ? 15 : 18, weight: .semibold))
                .frame(width: 34, height: 34)
                .background(Circle().fill(Color.black.opacity(expanded ? (focused ? 0.78 : 0.42) : 0)))
            if expanded {
                Text(tab.title).font(.system(size: 23, weight: .semibold)).lineLimit(1).fixedSize()
                    .transition(.opacity)
            }
        }
    }
}

/// Collapsed: a 60 pt circle (the current tab raised). Expanded: the sidebar row.
struct RailRowStyle: ButtonStyle {
    var selected: Bool
    var expanded: Bool

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, selected: selected, expanded: expanded)
    }

    private struct Chrome: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let selected: Bool
        let expanded: Bool

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: expanded ? 16 : 30, style: .continuous)
            configuration.label
                .foregroundStyle(focused ? Palette.focusInk : .white.opacity(expanded || selected ? 0.92 : 0.8))
                .padding(.horizontal, 13)
                .frame(maxWidth: expanded ? .infinity : 60, minHeight: SideRail.rowHeight, maxHeight: SideRail.rowHeight, alignment: .leading)
                .background {
                    if focused {
                        shape.fill(Color.white.opacity(0.9))
                            .shadow(color: .black.opacity(PerformanceProfile.isConstrained ? 0 : 0.25),
                                    radius: PerformanceProfile.isConstrained ? 0 : 14, y: 6)
                    } else if selected {
                        shape.fill(Color.white.opacity(0.22))
                    }
                }
                .scaleEffect(focused ? (configuration.isPressed ? 1.0 : 1.04) : 1)
                .animation(Motion.focus, value: focused)
                .environment(\.rowFocused, focused)
        }
    }
}

// MARK: - C. Top bar

struct TopBar: View {
    let tabs: [AppTab]
    var navFocus: FocusState<NavFocus?>.Binding
    let select: (AppTab) -> Void
    let close: () -> Void
    @EnvironmentObject private var router: Router
    @EnvironmentObject private var topBarVisibility: TopBarVisibility

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 8) {
                ForEach(tabs) { tab in
                    Button { select(tab) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: tab.systemImage).font(.system(size: 20, weight: .semibold))
                            Text(tab.title).font(.system(size: 26, weight: .semibold))
                        }
                    }
                    .buttonStyle(GlassTabStyle(selected: tab == router.tab))
                    .focused(navFocus, equals: .tab(tab))
                }
                Spacer().frame(width: 20)
                ClockText()
                    .padding(.trailing, 14)
            }
            .padding(.horizontal, 12)
            .frame(height: 68)
            .background { NavGlass(shape: Capsule(), tinted: false) }
        }
        .frame(maxWidth: .infinity, alignment: .top)
        .padding(.top, 36)
        .opacity(router.tab == .home && !topBarVisibility.visible && navFocus.wrappedValue == nil ? 0 : 1)
        .animation(Motion.popover, value: topBarVisibility.visible)
        .onExitCommand { close() }
    }
}

/// Home tells the top bar to fade once focus moves below the first row.
@MainActor
final class TopBarVisibility: ObservableObject {
    /// Publishes only on a real change (Home sets it on every focus move).
    private var _visible = true
    var visible: Bool {
        get { _visible }
        set { guard newValue != _visible else { return }; objectWillChange.send(); _visible = newValue }
    }
}

struct GlassTabStyle: ButtonStyle {
    var selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        Chrome(configuration: configuration, selected: selected)
    }

    private struct Chrome: View {
        @Environment(\.isFocused) private var focused
        let configuration: Configuration
        let selected: Bool

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Palette.focusInk : .white)
                .padding(.horizontal, 22)
                .frame(height: 52)
                .background(Capsule().fill(focused ? Palette.focusFill : (selected ? Palette.glassRaised : .clear)))
                .scaleEffect(focused ? 1.05 : 1)
                .animation(Motion.focus, value: focused)
        }
    }
}
