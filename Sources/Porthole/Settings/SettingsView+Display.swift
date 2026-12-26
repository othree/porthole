import AppKit
import GridSnap
import SwiftUI

// A window's Display page. Its options take effect at once.
extension SettingsView {
    @ViewBuilder
    func display(id: UUID) -> some View {
        if let config = model.configs[id] {
            Form {
                windowSection(id: id)
                scheduleSection(id: id, config: config)
                protectSection(id: id, config: config)
                soundSection(id: id, config: config)
            }
            .formStyle(.grouped)
        } else {
            Text(L("這個視窗還沒儲存。按「儲存並連線」之後就能設定顯示方式。"))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func windowSection(id: UUID) -> some View {
        Section {
            Toggle(L("顯示視窗"), isOn: model.binding(id, \.hidden, inverted: true))
            Picker(L("群組"), selection: model.windowGroupBinding(id)) {
                Text(L("無")).tag(UUID?.none)
                ForEach(model.groups) { group in
                    Text(group.name.isEmpty ? L("未命名群組") : group.name).tag(UUID?.some(group.id))
                }
                Divider()
                Text(L("新增群組…")).tag(UUID?.some(SettingsModel.newGroupTag))
            }
            if let group = model.groupID(of: id) {
                // The group itself, edited here too, so a new one needs no trip to the General page.
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L("群組名稱"), text: model.groupBinding(group, \.name), prompt: Text(L("群組名稱")))
                        .textFieldStyle(.roundedBorder)
                    HStack(spacing: 16) {
                        Toggle(L("只播放一個"), isOn: model.groupBinding(group, \.onePlaying))
                        Toggle(L("只有一個有聲音"), isOn: model.groupBinding(group, \.oneSound))
                    }
                    .toggleStyle(.checkbox)
                    caption(L("群組的設定會套用到群組裡的每個視窗。"))
                }
                .padding(.leading, 12)
            }
            Picker(L("尺寸"), selection: model.binding(id, \.widgetSize)) {
                ForEach(WidgetSize.allCases, id: \.self) { size in
                    let points = WidgetGrid.shared.spec.size(size)
                    Text(L("%@ × %@（%@ × %@ px）", size.columns, size.rows, Int(points.width), Int(points.height))).tag(size)
                }
            }
            Picker(L("畫面"), selection: model.binding(id, \.fillMode)) {
                ForEach(FillMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker(L("視窗層級"), selection: model.binding(id, \.level)) {
                ForEach(WindowLevelMode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Toggle(L("顯示在所有桌面"), isOn: model.binding(id, \.allDesktops))
            Toggle(L("顯示串流資訊"), isOn: model.binding(id, \.showInfo))
            Picker(L("攝影機畫質"), selection: model.binding(id, \.cameraDetail)) {
                ForEach(CameraDetail.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help(L("攝影機有多個畫質的網址時，挑哪一個：剛好蓋住視窗的、再高一級的，或最高的"))
            if model.showsSlideshow(id) {
                Picker(L("輪播間隔"), selection: model.binding(id, \.slideInterval)) {
                    ForEach(SlideInterval.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help(L("清單或資料夾裡有多張圖片時，每張顯示多久再換下一張。暫停時停在目前這張"))
                Toggle(L("隨機順序"), isOn: model.binding(id, \.slideShuffle))
            }
            if model.showsWebImage(id) {
                Picker(L("網路圖片更新"), selection: model.binding(id, \.imageUpdate)) {
                    ForEach(ImageRefresh.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .help(L("網路上的圖片多久重新下載一次。下載過的圖片會存在這台 Mac 上，重開 app 時直接顯示；按「重新連線」一定會重新下載。本機圖片檔案有變動時會自動重新讀取"))
            }
        }
    }

    private func scheduleSection(id: UUID, config: WindowConfig) -> some View {
        Section(L("時段")) {
            Toggle(L("只在指定時段顯示或播放"), isOn: Binding(
                get: { config.schedule != nil },
                set: { on in model.updateWindow(id) { $0.schedule = on ? ShowSchedule() : nil }; model.refreshConfigs() }
            ))
            if let schedule = config.schedule {
                let set: (@escaping (inout ShowSchedule) -> Void) -> Void = { change in
                    model.updateWindow(id) { config in
                        guard var value = config.schedule else { return }
                        change(&value)
                        config.schedule = value
                    }
                    model.refreshConfigs()
                }
                LabeledContent(L("星期")) {
                    HStack(spacing: 4) {
                        // Monday first, as calendars here are laid out.
                        ForEach([2, 3, 4, 5, 6, 7, 1], id: \.self) { day in
                            let on = schedule.days.contains(day)
                            let toggle = { set { if on { $0.days.remove(day) } else { $0.days.insert(day) } } }
                            chip(ShowSchedule.dayNames[day - 1], on: on, width: 26,
                             spoken: Calendar.current.standaloneWeekdaySymbols[day - 1], action: toggle)
                        }
                    }
                }
                DatePicker(L("開始"), selection: Self.timeBinding(schedule.start) { minutes in set { $0.start = minutes } },
                           displayedComponents: .hourAndMinute)
                DatePicker(L("結束"), selection: Self.timeBinding(schedule.end) { minutes in set { $0.end = minutes } },
                           displayedComponents: .hourAndMinute)
                Picker(L("時段外"), selection: Binding(get: { schedule.mode }, set: { mode in set { $0.mode = mode } })) {
                    ForEach(ShowSchedule.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                caption(Self.scheduleExplanation(schedule))
            }
        }
    }

    static func scheduleExplanation(_ schedule: ShowSchedule) -> String {
        let overnight = L("結束早於開始時，會跨過午夜到隔天。")
        switch schedule.mode {
        case .show:
            if schedule.days.isEmpty { return L("沒有選任何一天，視窗不會出現。") }
            return L("%@顯示，其他時間隱藏並停止播放。", schedule.summary) + overnight
        case .play:
            if schedule.days.isEmpty { return L("沒有選任何一天，視窗一直是暫停的。") }
            return L("%@播放。時段結束時，正在播的會暫停，時段開始再自動繼續；", schedule.summary)
                + L("原本就是你暫停的，維持暫停。時段外按播放也可以看。") + overnight
        }
    }

    private func protectSection(id: UUID, config: WindowConfig) -> some View {
        Section(L("Protect 事件")) {
            if !model.protectReady {
                caption(L("先在「一般 › 連線」填好 UniFi Protect 的主機和 API 金鑰，攝影機偵測到東西時這個視窗就能放大或閃框。"))
            } else {
                Toggle(L("偵測到時提醒"), isOn: Binding(
                    get: { config.protectReaction != nil },
                    set: { on in model.updateWindow(id) { $0.protectReaction = on ? ProtectReaction() : nil }; model.refreshConfigs() }
                ))
                if let reaction = config.protectReaction {
                    let set: (@escaping (inout ProtectReaction) -> Void) -> Void = { change in
                        model.updateWindow(id) { config in
                            guard var value = config.protectReaction else { return }
                            change(&value)
                            config.protectReaction = value
                        }
                        model.refreshConfigs()
                    }
                    LabeledContent(L("事件")) {
                        HStack(spacing: 4) {
                            ForEach(ProtectEventKind.allCases, id: \.self) { kind in
                                let on = reaction.kinds.contains(kind)
                                chip(kind.title, on: on, width: 38) {
                                    set { if on { $0.kinds.remove(kind) } else { $0.kinds.insert(kind) } }
                                }
                            }
                        }
                    }
                    Picker(L("動作"), selection: Binding(get: { reaction.action }, set: { value in set { $0.action = value } })) {
                        ForEach(ProtectReaction.Action.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if reaction.action == .flash {
                        LabeledContent(L("顏色")) {
                            HStack(spacing: 8) {
                                ForEach(ProtectReaction.FlashColor.allCases, id: \.self) { color in
                                    let on = reaction.color == color
                                    Button { set { $0.color = color } } label: {
                                        Circle()
                                            .fill(Color(nsColor: color.nsColor))
                                            .frame(width: 18, height: 18)
                                            .overlay(Circle().strokeBorder(Color.primary.opacity(on ? 0.9 : 0), lineWidth: 2).padding(-4))
                                            .padding(4)
                                            .contentShape(Circle())
                                    }
                                    .buttonStyle(.plain)
                                    .help(color.title)
                                    .accessibilityLabel(color.title)
                                    .accessibilityAddTraits(on ? .isSelected : [])
                                }
                            }
                        }
                    }
                    Picker(L("持續"), selection: Binding(get: { reaction.seconds }, set: { value in set { $0.seconds = value } })) {
                        ForEach(Set([10, 15, 30, 60, reaction.seconds]).sorted(), id: \.self) { Text(L("%@ 秒", $0)).tag($0) }
                    }
                    caption(model.protectMatch(for: id, reaction: reaction))
                }
            }
        }
    }

    private func soundSection(id: UUID, config: WindowConfig) -> some View {
        Section {
            Toggle(L("靜音"), isOn: model.binding(id, \.muted))
            HStack {
                Image(systemName: VolumeIcon.name(volume: config.volume, muted: config.muted))
                    .accessibilityHidden(true)
                    .frame(width: 22)
                Slider(value: model.binding(id, \.volume), in: 0.05...1)
                    .accessibilityLabel(L("音量"))
                    .disabled(config.muted)
                Text("\(Int((config.volume * 100).rounded()))%")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)
            }
        } header: {
            Text(L("聲音（YouTube）"))
        } footer: {
            footnote(L("這一頁的選項會立刻生效，和視窗右鍵選單裡的是同一組設定。"))
        }
    }
}
