import AtlasCore
import SwiftUI

/// SK3: the skills matching the name typed in the task box, above the field: the name,
/// what it takes, a one-line description and where it comes from. Up and Down move,
/// Return or Tab uses one, Escape closes; a click uses one too. Nothing shows when
/// nothing matches, the agent offers no skills or the runtime can't list them.
struct SkillSuggestionList: View {
    @ObservedObject var model: AgentSkillsModel

    var body: some View {
        if model.showing {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.zero) {
                ForEach(model.matches) { skill in
                    let selected = skill.id == model.selected
                    Button { model.accept(skill) } label: { row(skill) }
                        .buttonStyle(.plain)
                        .atlasRow(selected: selected)
                        .help(skill.description)
                        .accessibilityLabel([model.marker + skill.name, skill.argumentHint ?? "", skill.description, skill.source.label]
                            .filter { !$0.isEmpty }.joined(separator: ", "))
                        .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(AtlasTheme.Space.xs)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Skill suggestions")
        }
    }

    private func row(_ skill: AgentSkill) -> some View {
        HStack(spacing: AtlasTheme.Space.s) {
            Text(model.marker + skill.name)
                .font(.system(size: AtlasTheme.TextSize.body, weight: .medium)).foregroundStyle(AtlasTheme.text)
                .lineLimit(1).truncationMode(.middle).layoutPriority(2)
            if let hint = skill.argumentHint, !hint.isEmpty {
                Text(hint).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).foregroundStyle(AtlasTheme.muted)
                    .lineLimit(1).layoutPriority(1)
            }
            Text(skill.description).font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
                .lineLimit(1).truncationMode(.tail)
            Spacer(minLength: AtlasTheme.Space.xs)
            Text(skill.source.label).font(.system(size: AtlasTheme.TextSize.footnote)).foregroundStyle(AtlasTheme.muted)
                .lineLimit(1).fixedSize()
        }
        .padding(.horizontal, AtlasTheme.Space.s)
        .frame(minHeight: AtlasRowHeight.regular.minHeight)
        .contentShape(Rectangle())
    }
}
