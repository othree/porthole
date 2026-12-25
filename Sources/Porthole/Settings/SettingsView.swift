import SwiftUI

/// The settings window: the sidebar, the page chosen in it, and the bar that saves.
/// The pages are in its extensions.
struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                detail
                // Only the Source page and what "open" opens wait to be saved. Elsewhere the bar is
                // there only when a window still has changes, or when there is something to say.
                if (!model.showGeneral && model.tab == .source) || model.hasUnsavedChanges || !model.message.isEmpty {
                    Divider()
                    saveBar
                }
            }
        }
        .onChange(of: model.title, initial: true) { _, title in model.titleChanged?(title) }
        // PORTHOLE_SETTINGS_HEIGHT makes it taller in test builds, to see whole pages in a screenshot.
        .frame(width: 680, height: TestHooks.value("PORTHOLE_SETTINGS_HEIGHT").flatMap(Double.init) ?? 560)
    }

    private var saveBar: some View {
        HStack {
            Text(model.message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            if (!model.showGeneral && model.tab == .source) || model.hasUnsavedChanges {
                Button(L("儲存並連線")) { model.save() }
                    .keyboardShortcut(.defaultAction)
                    // Only the name, address and double-click action wait for this button.
                    .disabled(!model.hasUnsavedChanges)
                    .help(model.hasUnsavedChanges ? L("儲存名稱、網址和開啟項目的修改") : L("沒有需要儲存的修改。「一般」「顯示」頁的選項和滑鼠動作會立刻生效"))
            }
        }
        .padding(12)
    }

    @ViewBuilder
    private var detail: some View {
        if model.showGeneral {
            general
        } else if let index = model.items.firstIndex(where: { $0.id == model.selection }) {
            let id = model.items[index].id
            VStack(alignment: .leading, spacing: 0) {
                Picker("", selection: $model.tab) {
                    Text(L("來源")).tag(SettingsModel.Tab.source)
                    Text(L("顯示")).tag(SettingsModel.Tab.display)
                    Text(L("滑鼠")).tag(SettingsModel.Tab.mouse)
                }
                .modifier(TabBar(width: 260))

                Group {
                    switch model.tab {
                    case .source: source(index: index, id: id)
                    case .display: display(id: id)
                    case .mouse: mouse(index: index, id: id)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .onChange(of: model.items[index].url) { model.urlChanged(for: id) }
            // A view per window, so moving to another window is not taken for an edit.
            .id(id)
        } else {
            Text(L("按左下角的 + 新增一個視窗"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
