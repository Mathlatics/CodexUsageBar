import SwiftUI
import AppKit

/// Native pull-down menus need an explicit AppKit font; SwiftUI's label font
/// alone does not control the title drawn by the macOS menu button.
private struct CallChoiceMenu: NSViewRepresentable {
    let title: String
    let choices: [CallPeriodChoice]
    let selected: String
    let fontSize: CGFloat
    var prominent = false
    let select: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(select: select) }
    func makeNSView(context: Context) -> NSPopUpButton {
        let button = NSPopUpButton(frame: .zero, pullsDown: true)
        button.isBordered = false
        button.setContentHuggingPriority(.required, for: .horizontal)
        return button
    }
    func updateNSView(_ button: NSPopUpButton, context: Context) {
        context.coordinator.select = select
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        for choice in choices {
            let item = NSMenuItem(title: choice.title, action: #selector(Coordinator.choose(_:)), keyEquivalent: "")
            item.target = context.coordinator
            item.representedObject = choice.id
            item.state = choice.id == selected ? .on : .off
            menu.addItem(item)
        }
        button.menu = menu
        button.font = .systemFont(ofSize: fontSize, weight: prominent ? .semibold : .regular)
        button.contentTintColor = prominent ? .labelColor : .secondaryLabelColor
        button.setAccessibilityLabel(prominent ? "用量来源：\(title)，点击切换" : "时段筛选：\(title)")
        button.invalidateIntrinsicContentSize()
    }
    final class Coordinator: NSObject {
        var select: (String) -> Void
        init(select: @escaping (String) -> Void) { self.select = select }
        @objc func choose(_ item: NSMenuItem) {
            if let id = item.representedObject as? String { select(id) }
        }
    }
}

// Shared chrome: each provider supplies data and actions, not another layout.
struct CallPanelHeader<Actions: View>: View {
    @AppStorage("callDataSource.v1") private var source = "keeper"
    let currentSource: String
    let refreshing: Bool
    var allowsSwitching = true
    @ViewBuilder var actions: () -> Actions
    private var title: String { currentSource == "keeper" ? "CPA Keeper" : "OpenAI API" }
    private var icon: String { currentSource == "keeper" ? "server.rack" : "network" }
    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).frame(width: 16)
            if allowsSwitching {
                CallChoiceMenu(title: title, choices: [CallPeriodChoice(id: "keeper", title: "CPA Keeper"), CallPeriodChoice(id: "openai", title: "OpenAI API")], selected: currentSource, fontSize: 15, prominent: true, select: selectSource)
                .fixedSize()
                .help("切换 CPA Keeper / OpenAI API")
                .accessibilityLabel("用量来源：\(title)，点击切换")
            } else { Text(title).font(.system(size: 15, weight: .semibold)) }
            ProgressView().controlSize(.mini).opacity(refreshing ? 1 : 0)
                .accessibilityHidden(!refreshing)
            Spacer(minLength: 4)
            actions()
        }
        .padding(.leading, 3)
    }

    private func selectSource(_ value: String) {
        guard source != value else { return }
        source = value
    }
}

struct CallDetailsButton: View {
    let action: () -> Void
    var body: some View {
        Button("详情 ↗", action: action)
            .buttonStyle(.plain).font(.caption).foregroundStyle(.blue)
    }
}

struct CallFieldsLabel: View {
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "list.bullet.rectangle").frame(width: 12)
            Text("显示字段")
        }.font(.caption2).foregroundStyle(.secondary)
    }
}

struct CallSectionHeader<Control: View>: View {
    @ViewBuilder var control: () -> Control
    var body: some View {
        HStack {
            Spacer()
            control().frame(height: 18)
        }.frame(height: 20)
    }
}

struct CallFieldPreset {
    let title: String
    let apply: () -> Void
}
struct CallFieldsPicker<Fields: View>: View {
    let presets: [CallFieldPreset]
    let count: Int
    let done: () -> Void
    var showsDone = true
    @ViewBuilder var fields: () -> Fields
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("显示字段").font(.caption.weight(.semibold))
            HStack(spacing: 6) {
                ForEach(presets.indices, id: \.self) { index in
                    Button(presets[index].title, action: presets[index].apply)
                }
            }.buttonStyle(.bordered)
            Divider()
            ScrollView {
                VStack(spacing: 0) { fields() }
            }.frame(height: min(260, CGFloat(count) * 29))
            Divider()
            HStack {
                Text("自动保存 · 超过 4 项分行显示").font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if showsDone { Button("完成", action: done).buttonStyle(.borderless) }
            }
        }.font(.caption).padding(8).frame(width: 300)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8)).padding(10)
    }
}
struct CallFieldRow: View {
    let title: String
    @Binding var selected: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let moveUp: () -> Void
    let moveDown: () -> Void
    var body: some View {
        HStack {
            Toggle(title, isOn: $selected).toggleStyle(.checkbox)
            Spacer()
            Button(action: moveUp) { Image(systemName: "arrow.up") }
                .disabled(!canMoveUp).help("上移 " + title)
            Button(action: moveDown) { Image(systemName: "arrow.down") }
                .disabled(!canMoveDown).help("下移 " + title)
        }.font(.caption).buttonStyle(.borderless).frame(height: 29)
    }
}

struct CallModelFilterHeader<Content: View>: View {
    let summary: String
    let filtered: Bool
    let clear: () -> Void
    @Binding var isPresented: Bool
    @ViewBuilder var content: () -> Content
    var body: some View {
        HStack(spacing: 4) {
            Button { isPresented.toggle() } label: {
                HStack(spacing: 4) {
                    Text("模型")
                    Image(systemName: filtered ? "line.3.horizontal.decrease.circle.fill" : "chevron.down")
                        .font(.system(size: 8))
                }
            }.buttonStyle(.plain)
                .help("筛选模型：" + summary).accessibilityLabel("模型筛选：" + summary)
                .popover(isPresented: $isPresented) {
                    content().frame(width: 300).padding(10)
                }
            if filtered {
                Button(action: clear) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("清除模型筛选").accessibilityLabel("清除模型筛选")
            }
        }.font(.caption2).foregroundStyle(filtered ? Color.blue : Color.secondary)
    }
}

struct CallModelPicker: View {
    let models: [String]
    let multiple: Bool
    let allSelected: Bool
    let isSelected: (String) -> Bool
    let toggle: (String) -> Void
    let reset: () -> Void
    let done: () -> Void
    let note: String

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("模型筛选").font(.caption.weight(.semibold))
                Spacer()
                Text(multiple ? "可多选" : "单选").font(.caption2).foregroundStyle(.secondary)
            }
            Button(action: reset) {
                HStack(spacing: 6) {
                    Image(systemName: allSelected ? "checkmark.square.fill" : "square").frame(width: 14)
                    Text("全部模型")
                    Spacer()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(models, id: \.self) { model in
                        Button { toggle(model) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: isSelected(model) ? "checkmark.square.fill" : "square").frame(width: 14)
                                Text(model).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                            }.frame(height: 25).contentShape(Rectangle())
                        }.buttonStyle(.plain).help(model)
                            .accessibilityLabel(model).accessibilityValue(isSelected(model) ? "已选" : "未选")
                    }
                    if models.isEmpty { Text("所选时段暂无模型").foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 60) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(240, max(60, CGFloat(models.count) * 25)))
            Text(note).font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Divider()
            HStack {
                Button("重置", action: reset)
                Spacer()
                Button("完成", action: done)
            }.buttonStyle(.borderless)
        }.font(.caption).padding(8)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct CallPeriodChoice: Identifiable {
    let id: String
    let title: String
}
struct CallUpdatedRow: View {
    let updated: Date?
    let note: String
    var body: some View {
        HStack(spacing: 8) {
            Text(note).lineLimit(1).truncationMode(.middle).help(note)
            Spacer(minLength: 0)
            Text(updated.map { "更新 \($0.formatted(date: .omitted, time: .shortened))" } ?? "尚未更新").fixedSize()
        }.font(.caption2).foregroundStyle(.secondary)
    }
}

struct CallMetricValue: Identifiable {
    let title: String
    let value: String
    var id: String { title }
}
struct CallMetricGrid: View {
    let values: [CallMetricValue]
    var columns = 3
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: columns), spacing: 4) {
            ForEach(values) { MetricTile(title: $0.title, value: $0.value, compact: true) }
        }
    }
}

struct CallTableColumn: Identifiable {
    let title: String
    let width: CGFloat
    var id: String { title }
}
struct CallTableCell { let text: String; let help: String }
struct CallTableRow: Identifiable {
    let id: String
    let cells: [CallTableCell]
    var failed: Bool? = nil
}
struct CallDataTable: View {
    let columns: [CallTableColumn]
    let rows: [CallTableRow]
    var showsStatus = false
    var reservesStatusSpace = true
    var modelHeader: AnyView? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 5) {
                if showsStatus || reservesStatusSpace { Color.clear.frame(width: 14, height: 1) }
                ForEach(columns) { column in
                    Group {
                        if column.title == "模型", let modelHeader { modelHeader }
                        else { Text(column.title).font(.caption2).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8) }
                    }.frame(width: column.width, alignment: .leading)
                }
            }.frame(height: 14)
            Divider()
            ForEach(rows) { row in
                HStack(spacing: 5) {
                    if showsStatus {
                        Image(systemName: row.failed == true ? "xmark.circle.fill" : "checkmark.circle.fill")
                            .foregroundStyle(row.failed == true ? Color.red : Color.green)
                            .frame(width: 14).help(row.failed == true ? "失败" : "成功")
                            .accessibilityLabel(row.failed == true ? "失败" : "成功")
                    } else if reservesStatusSpace {
                        Color.clear.frame(width: 14, height: 1)
                    }
                    ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                        let cell = row.cells[index]
                        Text(cell.text).lineLimit(1).truncationMode(.middle)
                            .frame(width: column.width, alignment: .leading).help(cell.help)
                    }
                }.font(.caption).monospacedDigit().frame(height: 14)
            }
        }
    }
}

struct CallPanelSurface: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(9).background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
    }
}
