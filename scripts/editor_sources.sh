# Sourced by the harnesses that build a file's editor by itself (test_file_viewer,
# test_key_bindings, test_search_reveal, test_theme_change): the app's files it takes,
# in one list, so that a new one is added once.
editor_sources=(
  scripts/test_no_sound.swift
  Atlas/Models/WorkspaceModel.swift Atlas/Models/WorkbenchModel.swift Atlas/Models/DocumentModel.swift
  Atlas/Models/SessionReviewModel.swift Atlas/Models/ChangesPatchModel.swift Atlas/Models/FilesModel.swift Atlas/Models/InspectionQueue.swift
  Atlas/Models/InspectionCoordinator*.swift Atlas/Models/FileLookupModels.swift Atlas/Models/RepositoryModel.swift Atlas/Models/FileFind.swift
  Atlas/Views/AtlasTheme.swift Atlas/Views/SearchSwitch.swift Atlas/Views/FileViewer.swift Atlas/Views/FilePreview.swift Atlas/Views/FindBar.swift
  Atlas/Views/FileTextView.swift Atlas/Views/FileTextCommands.swift Atlas/Views/FileTextCursors.swift Atlas/Views/FileTextFolds.swift Atlas/Views/FileTextSharing.swift
  Atlas/Views/CodeEditorView.swift Atlas/Views/EditorDecorations.swift Atlas/Views/EditorMinimap.swift Atlas/Views/EditorStickyScroll.swift
)
