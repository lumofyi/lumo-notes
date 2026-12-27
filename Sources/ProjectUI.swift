import AppKit
import SwiftUI

// MARK: - 新建/切换事项所属项目的下拉选择器(弹出式,含快速新建)

struct ProjectPickerView: View {
    @ObservedObject private var store = ProjectStore.shared
    let current: UUID?
    let onSelect: (UUID?) -> Void
    @State private var newName = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("选择项目")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 6)
                .padding(.bottom, 2)

            row(name: "无项目", color: Color.secondary.opacity(0.4), selected: current == nil) {
                onSelect(nil)
            }

            // 已归档的项目不出现在新选项里(保持下拉框清爽),但如果事项当前就标着一个已归档
            // 项目,仍然把它显示出来,不然用户会看不到自己东西到底是什么项目、也没法切走
            let selectable = store.projects.filter { !$0.archived || $0.id == current }
            if !selectable.isEmpty {
                Divider().padding(.horizontal, 6)
                ForEach(selectable) { project in
                    row(name: project.name.isEmpty ? "未命名项目" : project.name,
                        color: ProjectPalette.color(project.colorIndex),
                        selected: current == project.id) {
                        onSelect(project.id)
                    }
                }
            }

            Divider().padding(.horizontal, 6)
            HStack(spacing: 6) {
                TextField("新建项目…", text: $newName)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .onSubmit(createAndSelect)
                Button(action: createAndSelect) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
        }
        .padding(.bottom, 2)
        .frame(width: 180)
    }

    private func row(name: String, color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(name)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func createAndSelect() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let project = store.add(name: name)
        newName = ""
        onSelect(project.id)
    }
}

// MARK: - 项目管理窗口(新建 / 改名 / 改色 / 排序 / 删除)

struct ProjectManagementView: View {
    @ObservedObject private var store = ProjectStore.shared
    @State private var newName = ""
    @State private var editingId: UUID?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                TextField("新建项目名称…", text: $newName)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(addProject)
                Button("添加", action: addProject)
                    .disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding(12)

            Divider()

            if store.projects.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "folder")
                        .font(.system(size: 32))
                        .foregroundColor(.secondary)
                    Text("还没有项目")
                        .foregroundColor(.secondary)
                    Text("新建项目后,添加待办时就能选择归到哪个项目")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        ForEach(activeProjects) { project in
                            projectRow(project)
                        }
                        .onMove { from, to in
                            var ids = activeProjects.map { $0.id }
                            ids.move(fromOffsets: from, toOffset: to)
                            store.reorderActive(ids: ids)
                        }
                    }
                    if !archivedProjects.isEmpty {
                        Section {
                            ForEach(archivedProjects) { project in
                                projectRow(project)
                            }
                        } header: {
                            Text("已归档 · 不出现在新建待办的选项里,数据仍保留")
                        }
                    }
                }
            }
        }
        .frame(minWidth: 380, minHeight: 360)
    }

    private func projectRow(_ project: Project) -> some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(ProjectPalette.colors.indices, id: \.self) { idx in
                    Button(action: { store.setColor(project.id, colorIndex: idx) }) {
                        HStack {
                            Circle().fill(ProjectPalette.colors[idx]).frame(width: 10, height: 10)
                            if idx == project.colorIndex {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Circle()
                    .fill(ProjectPalette.color(project.colorIndex))
                    .frame(width: 14, height: 14)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("更改颜色")

            if editingId == project.id {
                TextField("项目名称", text: Binding(
                    get: { project.name },
                    set: { store.rename(project.id, to: $0) }
                ))
                .textFieldStyle(.plain)
                .onSubmit { editingId = nil }
            } else {
                Text(project.name.isEmpty ? "未命名项目" : project.name)
                    .foregroundColor(project.archived ? .secondary : .primary)
                    .onTapGesture(count: 2) { editingId = project.id }
            }

            Spacer()

            Text("\(todoCount(project.id)) 项待办")
                .font(.caption)
                .foregroundColor(.secondary)

            Button(action: { editingId = project.id }) {
                Image(systemName: "pencil")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("改名")

            Button(action: { store.setArchived(project.id, archived: !project.archived) }) {
                Image(systemName: project.archived ? "tray.and.arrow.up" : "archivebox")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help(project.archived ? "取消归档,重新出现在新建待办的选项里" : "归档:不再出现在新建待办的选项里,但事项和历史完成记录都保留")

            Button(action: { store.remove(project.id) }) {
                Image(systemName: "trash")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("彻底删除项目(事项本身保留,仅取消归属;想保留归属关系就用归档)")
        }
        .padding(.vertical, 3)
    }

    private var activeProjects: [Project] { store.projects.filter { !$0.archived } }
    private var archivedProjects: [Project] { store.projects.filter { $0.archived } }

    private func todoCount(_ projectId: UUID) -> Int {
        NoteStore.shared.notes.reduce(0) { acc, note in
            acc + note.items.filter { !$0.isGroup && !$0.done && $0.projectId == projectId }.count
        }
    }

    private func addProject() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        _ = store.add(name: name)
        newName = ""
    }
}

final class ProjectWindowController: NSWindowController {
    convenience init() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 440),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = "项目管理"
        window.center()
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ProjectManagementView())
        self.init(window: window)
    }
}
