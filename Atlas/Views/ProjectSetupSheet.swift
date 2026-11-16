import AtlasCore
import SwiftUI

/// FD3: shows the "Set up version control" sheet and the subfolder notice. Attached
/// once to the main window.
struct ProjectSetupPresenter: ViewModifier {
    @ObservedObject var model: ProjectSetupModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(get: { model.form != nil }, set: { if !$0 { model.dismiss() } })) {
                ProjectSetupSheet(model: model).atlasSheet()
            }
            .alert("Project added", isPresented: Binding(get: { model.notice != nil }, set: { if !$0 { model.notice = nil } })) {
                Button("OK") { model.notice = nil }
            } message: { Text(model.notice ?? "") }
    }
}

/// What Noon would do to make a folder a project, and the one click that does it:
/// before, the plan (files, folders to leave out, a name and email when Git has
/// none, warnings); while running, the step and Cancel; after a failure, the
/// sentence and Git's output.
struct ProjectSetupSheet: View {
    @ObservedObject var model: ProjectSetupModel

    var body: some View {
        if let form = model.form {
            VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
                Text(ProjectSetupText.title(form.folderName)).font(.title3.weight(.semibold))
                    .lineLimit(2).help(form.root)
                if let operation = model.operation {
                    progress(operation)
                } else {
                    plan(form)
                }
                buttons(form)
            }
            .padding(AtlasTheme.Space.xxl).frame(width: 520, alignment: .leading)
            .interactiveDismissDisabled(model.isRunning)
        }
    }

    // MARK: Before

    @ViewBuilder private func plan(_ form: ProjectSetupForm) -> some View {
        Text(form.isUnborn ? ProjectSetupText.unbornExplanation : ProjectSetupText.explanation)
            .fixedSize(horizontal: false, vertical: true)
        if form.isUnborn {
            Text(ProjectSetupText.hooksNote).font(.callout).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
        }
        Text(ProjectSetupText.summary(form.plan)).font(.callout.monospacedDigit()).foregroundStyle(AtlasTheme.muted)
        if form.showsExclusions { exclusions(form) }
        if form.asksIdentity { identity(form) }
        ForEach(ProjectSetupText.warnings(form.plan), id: \.self) { line in
            Label(line, systemImage: "exclamationmark.triangle.fill").font(.callout)
                .foregroundStyle(AtlasTheme.amber).fixedSize(horizontal: false, vertical: true)
        }
        if let error = model.startError {
            Text(error).font(.callout).foregroundStyle(AtlasTheme.failure).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func exclusions(_ form: ProjectSetupForm) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            Text(ProjectSetupText.leaveOut).fontWeight(.medium)
            ScrollView {
                VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
                    ForEach(form.plan.heavyFolders) { folder in
                        Toggle(ProjectSetupText.heavy(folder), isOn: excluded(folder.path)).toggleStyle(.checkbox)
                            .help(folder.path)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(maxHeight: 160).fixedSize(horizontal: false, vertical: form.plan.heavyFolders.count <= 6)
        }.disabled(model.starting)
    }

    private func excluded(_ path: String) -> Binding<Bool> {
        Binding(get: { model.form?.excluded.contains(path) == true },
                set: { on in if on { model.form?.excluded.insert(path) } else { model.form?.excluded.remove(path) } })
    }

    private func identity(_ form: ProjectSetupForm) -> some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.s) {
            Text(ProjectSetupText.identityPrompt).font(.callout).foregroundStyle(AtlasTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            TextField("Name", text: Binding(get: { model.form?.name ?? "" }, set: { model.form?.name = $0 }))
            TextField("Email", text: Binding(get: { model.form?.email ?? "" }, set: { model.form?.email = $0 }))
        }.textFieldStyle(.roundedBorder).disabled(model.starting)
    }

    // MARK: Running and after

    @ViewBuilder private func progress(_ operation: ProjectSetupOperation) -> some View {
        if operation.state.isRunning {
            // The task service reports steps, not files done: the bar moves without a fraction.
            ProgressView().progressViewStyle(.linear)
            Text(ProjectSetupText.step(operation)).font(.callout).foregroundStyle(AtlasTheme.muted)
        } else {
            Text(ProjectSetupText.failure(operation)).foregroundStyle(operation.state == .cancelled ? AtlasTheme.text : AtlasTheme.failure)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let output = operation.outputTail {
                DisclosureGroup("Git’s output") {
                    ScrollView {
                        Text(output).font(.system(size: AtlasTheme.TextSize.caption, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 180)
                    if operation.outputTruncated {
                        Text("Only the end of the output is shown.").font(.caption).foregroundStyle(AtlasTheme.muted)
                    }
                }.font(.callout)
            }
        }
    }

    @ViewBuilder private func buttons(_ form: ProjectSetupForm) -> some View {
        HStack {
            Spacer()
            if let operation = model.operation {
                if operation.state.isRunning {
                    Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction).disabled(!operation.canCancel)
                } else {
                    Button("Close") { model.dismiss() }.keyboardShortcut(.defaultAction)
                }
            } else {
                Button("Cancel") { model.dismiss() }.keyboardShortcut(.cancelAction).disabled(model.starting)
                Button(model.starting ? "Starting…" : "Set Up and Add") { model.start() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.atlasProminent)
                    .disabled(model.starting || !form.canSubmit)
            }
        }
    }
}
