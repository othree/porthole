import SwiftUI

// The list of windows, by group, which can be dragged from one group to another.
extension SettingsView {
    /// What the sidebar can have selected.
    private enum Page: Hashable {
        case general
        case window(UUID)
    }

    /// The model keeps "general or a window" as two values; the sidebar list wants one.
    private var page: Binding<Page?> {
        Binding(
            get: { model.showGeneral ? .general : model.selection.map(Page.window) },
            set: { page in
                // What was said about the page being left does not belong on the next one.
                if page != nil { model.message = "" }
                switch page {
                case .general:
                    model.showGeneral = true
                    model.selection = nil
                case .window(let id):
                    model.showGeneral = false
                    model.selection = id
                case nil:
                    break
                }
            }
        )
    }

    var sidebar: some View {
        VStack(spacing: 0) {
            List(selection: page) {
                sidebarRow(L("一般"), symbol: "gearshape", tag: .general)
                    .tag(Page.general)
                Section {
                    windowRows(group: nil)
                } header: {
                    groupHeader(L("視窗"), group: nil)
                }
                ForEach(model.groups) { group in
                    Section {
                        windowRows(group: group.id)
                    } header: {
                        groupHeader(group.name.isEmpty ? L("未命名群組") : group.name, group: group.id)
                    }
                }
            }
            .listStyle(.sidebar)
            .onDrop(of: [.fileURL, .url, WindowRef.type], delegate: AddDrop(model: model))
            .overlay {
                if model.dropTargeted {
                    RoundedRectangle(cornerRadius: 6)
                        .strokeBorder(Color.accentColor, lineWidth: 2)
                        .padding(4)
                        .allowsHitTesting(false)
                }
            }
            .help(L("把網址、圖片、資料夾或清單檔案拖到這裡，新增一個視窗"))
            Divider()
            HStack(spacing: 2) {
                Button { model.add() } label: {
                    Image(systemName: "plus").frame(width: 22, height: 20)
                }
                .help(L("新增視窗"))
                .accessibilityLabel(L("新增視窗"))
                Button { model.removeSelected() } label: {
                    Image(systemName: "minus").frame(width: 22, height: 20)
                }
                .help(L("移除選取的視窗"))
                .accessibilityLabel(L("移除選取的視窗"))
                .disabled(model.selection == nil)
                Spacer()
            }
            .buttonStyle(.borderless)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .frame(width: 190)
    }

    /// A sidebar row with its symbol in a column of fixed width, so the names line up and
    /// have some air between symbol and text.
    /// A selected row is filled with the accent colour, so its icon turns white to stay visible.
    private func sidebarRow(_ title: String, symbol: String, tag: Page) -> some View {
        HStack(spacing: 9) {
            Image(systemName: symbol)
                .accessibilityHidden(true)
                .foregroundStyle(page.wrappedValue == tag ? Color.white : Color.accentColor)
                .frame(width: 22, alignment: .center)
            Text(title)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
        // Room before the symbol, kept at rest too, so the box a dragged row shows has a margin
        // there: the picture of the row is cut where this room starts.
        .padding(.leading, 6)
    }

    /// The windows in a group, or in none, in the sidebar. A window dragged onto one of them, or onto
    /// the placeholder of an empty group, moves into that group.
    @ViewBuilder
    private func windowRows(group: UUID?) -> some View {
        let members = model.items.filter { model.groupID(of: $0.id) == group }
        ForEach(members) { item in
            let lifted = model.dragLifted == item.id
            sidebarRow(item.name.isEmpty ? L("未命名") : item.name, symbol: model.symbol(for: item), tag: .window(item.id))
                // A box around the row while its drag starts, so the picture the system takes of the
                // row has one. It is drawn outwards from the row and takes no room of its own: room
                // that came and went with the box made the row jump under the pointer.
                // The picture is cut at the edges of the row's cell, so the box has to stay inside:
                // the cell is taller than the row by more than the box needs, the symbol's column
                // already leaves some air at the left, where the cell starts, and the room kept
                // free at the right below holds the box there when a long name fills the row.
                .background {
                    if lifted {
                        RoundedRectangle(cornerRadius: 7)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Color(nsColor: .separatorColor)))
                            .padding(.trailing, -6)
                            .padding(.vertical, -3)
                    }
                }
                // Always there, lifted or not, so nothing moves when the box shows.
                .padding(.trailing, 6)
                // The whole row, not only its words, takes a dragged window.
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                // The list's own way to drag a row: unlike onDrag, it leaves a click to select the row,
                // and the system draws the row as it follows the pointer, sharp on any screen.
                .itemProvider {
                    model.dragging = item.id
                    model.pressedRow = item.id
                    return WindowRef.provider(item.id)
                }
                .listRowBackground(dropHighlight(group))
                .onDrop(of: [WindowRef.type], delegate: GroupDrop(group: group, row: item.id, model: model))
                .tag(Page.window(item.id))
        }
        if members.isEmpty, !model.groups.isEmpty {
            // A box of its own size, so there is room to drop a window into an empty group.
            Text(L("把視窗拖到這裡"))
                .font(.callout)
                .foregroundStyle(.tertiary)
                .frame(maxWidth: .infinity, minHeight: 40)
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .strokeBorder(Color(nsColor: .separatorColor), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                )
                .padding(.leading, 6)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
                .listRowBackground(dropHighlight(group))
                .onDrop(of: [WindowRef.type], delegate: GroupDrop(group: group, row: nil, model: model))
                .selectionDisabled()
        }
    }

    /// A group's title, which also takes a window dragged onto it.
    private func groupHeader(_ title: String, group: UUID?) -> some View {
        Text(title)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onDrop(of: [WindowRef.type], delegate: GroupDrop(group: group, row: SettingsModel.headerRow, model: model))
    }

    /// Behind the whole of the group a dragged window would move into: the rows' own
    /// backgrounds, which touch, so the group shows as one block.
    private func dropHighlight(_ group: UUID?) -> AnyView? {
        guard let target = model.dropTarget, target.group == group else { return nil }
        return AnyView(
            Rectangle()
                .fill(Color.accentColor.opacity(0.2))
                .padding(.horizontal, 10)
        )
    }
}
