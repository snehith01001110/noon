import AtlasCore
import SwiftUI

/// PL14: where the guide's callouts point: the real controls, by anchor.
enum GuideAnchor: Hashable { case composer, taskList, map, navigator }

struct GuideAnchors: PreferenceKey {
    static let defaultValue: [GuideAnchor: Anchor<CGRect>] = [:]
    static func reduce(value: inout [GuideAnchor: Anchor<CGRect>], nextValue: () -> [GuideAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Marks this view as where a guide callout may point.
    func guideAnchor(_ anchor: GuideAnchor) -> some View {
        anchorPreference(key: GuideAnchors.self, value: .bounds) { [anchor: $0] }
    }

    /// The guide's callout over the window, beside the control its step is about;
    /// only the card takes clicks.
    func guideCallouts(_ guide: GuideModel, store: AtlasStore) -> some View {
        overlayPreferenceValue(GuideAnchors.self) { anchors in GuideOverlay(guide: guide, store: store, anchors: anchors) }
    }
}

/// Observes the guide itself, so a step's change redraws only the callout.
struct GuideOverlay: View {
    @ObservedObject var guide: GuideModel
    let store: AtlasStore
    let anchors: [GuideAnchor: Anchor<CGRect>]

    var body: some View {
        GeometryReader { geometry in
            // The welcome card already asks for a project, so that step draws no callout
            // (the guide still moves through it). The tools step keeps its install links.
            if let step = guide.step, step != .addProject {
                let place = GuideCallout.place(step, facts: guide.facts, anchors: anchors, in: geometry)
                GuideCallout(step: step, guide: guide, store: store)
                    .frame(width: place.width)
                    .offset(x: place.minX, y: place.minY)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        // The steps about the task box and the list bring the Tasks tab forward, so what
        // the callout points at is on screen.
        .onChange(of: guide.step, initial: true) { _, step in
            if step == .startTwo || step == .firstFinished || (step == .firstToken && guide.facts.needsYou) { store.workspace.showTasks() }
        }
    }
}

struct GuideCallout: View {
    static let width: CGFloat = 300
    let step: FirstSessionGuide.Step
    @ObservedObject var guide: GuideModel
    let store: AtlasStore
    @Environment(\.openWindow) private var openWindow

    /// Beside the control: right of the composer or the task list, inside the map's
    /// top left; kept in the window.
    static func place(_ step: FirstSessionGuide.Step, facts: FirstSessionGuide.Facts, anchors: [GuideAnchor: Anchor<CGRect>],
                      in geometry: GeometryProxy) -> CGRect {
        let target: GuideAnchor = switch step {
        // Before any project the sidebar is empty and the map shows the welcome card:
        // these sit in the sidebar.
        case .tools, .addProject: .navigator
        case .startTwo: .composer
        case .firstFinished: .taskList
        case .firstToken: facts.needsYou ? .taskList : .map
        case .readMap, .done: .map
        }
        let size = geometry.size
        // A control not on screen: the card sits in the map's corner instead.
        let shown: GuideAnchor = anchors[target] != nil ? target : .map
        guard let anchor = anchors[shown] else {
            return CGRect(x: max(AtlasTheme.Space.xl, (size.width - width) / 2), y: AtlasTheme.Space.xxxl * 3, width: width, height: 0)
        }
        let rect = geometry[anchor]
        let height: CGFloat = 230
        if shown == .navigator {
            let inside = min(width, rect.width - AtlasTheme.Space.l * 2)
            return CGRect(x: rect.minX + AtlasTheme.Space.l, y: min(rect.minY + AtlasTheme.Space.xxxl * 4, size.height - height - AtlasTheme.Space.m),
                          width: inside, height: 0)
        }
        var point = shown == .map
            ? CGPoint(x: rect.minX + AtlasTheme.Space.xxl, y: rect.minY + AtlasTheme.Space.xxxl * 3)
            : CGPoint(x: rect.maxX + AtlasTheme.Space.l, y: shown == .composer ? rect.maxY - height : rect.minY + AtlasTheme.Space.xxxl)
        point.x = min(max(AtlasTheme.Space.m, point.x), size.width - width - AtlasTheme.Space.m)
        point.y = min(max(AtlasTheme.Space.m, point.y), size.height - height - AtlasTheme.Space.m)
        return CGRect(origin: point, size: CGSize(width: width, height: 0))
    }

    var body: some View {
        let facts = guide.facts
        VStack(alignment: .leading, spacing: AtlasTheme.Space.m) {
            Text(FirstSessionGuideText.title(step, facts: facts)).font(.system(size: AtlasTheme.TextSize.body, weight: .semibold))
            Text(FirstSessionGuideText.body(step, facts: facts)).font(.system(size: AtlasTheme.TextSize.small))
                .foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            actions
            if step != .done {
                Button("Skip Guide") { guide.skip() }.buttonStyle(.link).font(.system(size: AtlasTheme.TextSize.caption))
                    .help("Close the guide")
            }
        }
        .padding(AtlasTheme.Space.l)
        .background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.card))
        .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.accent.opacity(0.6)))
        .shadow(color: .black.opacity(0.4), radius: AtlasTheme.Space.l)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Guide: \(FirstSessionGuideText.title(step, facts: facts))")
    }

    @ViewBuilder private var actions: some View {
        switch step {
        case .tools:
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                ForEach(FirstSessionGuideText.installPages, id: \.name) { page in
                    Link("Get \(page.name)", destination: page.url).font(.system(size: AtlasTheme.TextSize.small))
                }
                Button("Rescan") { store.rescanTools() }.controlSize(.small)
            }
        case .addProject:
            Button("Add Project…") { store.addProject() }.buttonStyle(.atlasProminent).disabled(!store.runtimeReady)
        case .startTwo:
            VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
                ForEach(FirstSessionGuideText.suggestions, id: \.self) { suggestion in
                    Button { store.workspace.showTasks(); guide.suggestion = suggestion } label: {
                        Text(suggestion).font(.system(size: AtlasTheme.TextSize.small)).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, AtlasTheme.Space.m).padding(.vertical, AtlasTheme.Space.s)
                            .background(AtlasTheme.raised, in: RoundedRectangle(cornerRadius: AtlasTheme.Radius.control))
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain).help("Put this in the task box")
                }
            }
        case .readMap, .firstToken, .firstFinished:
            Button("Got It") { guide.acknowledge() }.controlSize(.small)
        case .done:
            HStack(spacing: AtlasTheme.Space.m) {
                Button("Open Help") { HelpModel.shared.show(); openWindow(id: HelpModel.windowID); guide.acknowledge() }
                    .controlSize(.small)
                Button("Close") { guide.acknowledge() }.controlSize(.small).buttonStyle(.atlasProminent)
            }
        }
    }
}
