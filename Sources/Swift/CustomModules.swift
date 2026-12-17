import SwiftUI

// MARK: - 自定义应用定义（2.2 自助添加）

enum CustomFormat: String, Codable, CaseIterable, Hashable {
    case plist, json
    var label: String { self == .plist ? "plist" : "JSON" }
}

enum CustomValueType: String, Codable, CaseIterable, Hashable {
    case bool, string, number
    var label: String {
        switch self {
        case .bool: return "布尔"
        case .string: return "字符串"
        case .number: return "数字"
        }
    }
}

/// 用户自助添加的应用规则；可导出为 JSON 分享，导入时校验字段。
struct CustomModuleDef: Identifiable, Codable, Hashable {
    var id: String = UUID().uuidString
    var name: String = ""
    var bundleID: String = ""
    var relativePath: String = ""
    var format: CustomFormat = .plist
    var keyPath: String = ""
    var valueType: CustomValueType = .bool
    var onValue: String = "true"
    var offValue: String = "false"
    var freeze: Bool = false

    /// enabledStates / outcomes / logs 的键，避免与内置模块 id 冲突。
    var stateKey: String { "custom-\(id)" }

    /// 传给 ZBCustomStore 的字典。
    var engineDefinition: [String: Any] {
        [
            "id": id,
            "name": name,
            "bundleID": bundleID,
            "relativePath": relativePath,
            "format": format.rawValue,
            "keyPath": keyPath,
            "valueType": valueType.rawValue,
            "onValue": onValue,
            "offValue": offValue,
            "freeze": NSNumber(value: freeze),
        ]
    }

    /// 字段校验；返回 nil 表示可保存。与 ObjC 引擎的校验保持一致。
    var validationError: String? {
        let bundle = bundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        let rel = relativePath.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = keyPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "名称不能为空" }
        if bundle.isEmpty { return "Bundle ID 不能为空" }
        let bundleOK = CharacterSet(charactersIn:
            "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        if bundle.unicodeScalars.contains(where: { !bundleOK.contains($0) })
            || bundle.hasPrefix(".") || bundle.hasSuffix(".") || bundle.contains("..") {
            return "Bundle ID 格式不正确（只能包含字母、数字、点和连字符）"
        }
        if rel.isEmpty { return "配置文件路径不能为空" }
        if rel.hasPrefix("/") || rel.hasPrefix("~") { return "配置文件路径必须是相对路径（不要以 / 开头）" }
        for seg in rel.split(separator: "/", omittingEmptySubsequences: false) {
            if seg.isEmpty || seg == ".." || seg == "." {
                return "配置文件路径不能包含 .. 或空路径段"
            }
        }
        if key.isEmpty { return "键路径不能为空" }
        if key.split(separator: ".", omittingEmptySubsequences: false).contains(where: { $0.isEmpty }) {
            return "键路径不合法（点分隔的每一段都不能为空）"
        }
        if onValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "开启值不能为空" }
        if offValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "关闭值不能为空" }
        if valueType == .bool {
            let valid: Set<String> = ["true", "false", "1", "0", "yes", "no"]
            if !valid.contains(onValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
                || !valid.contains(offValue.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
                return "布尔值请填写 true / false（或 1 / 0）"
            }
        }
        if valueType == .number {
            if Double(onValue.trimmingCharacters(in: .whitespacesAndNewlines)) == nil
                || Double(offValue.trimmingCharacters(in: .whitespacesAndNewlines)) == nil {
                return "数字值请填写纯数字，如 1 或 0.5"
            }
        }
        return nil
    }

    /// 导出为可分享的 JSON 文本。
    var exportJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(self),
              let text = String(data: data, encoding: .utf8) else { return "" }
        return text
    }

    /// 解析导入文本：接受单个对象或对象数组。返回 (成功列表, 错误说明)。
    static func parseImport(_ text: String) -> ([CustomModuleDef], String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else {
            return ([], "请先粘贴规则 JSON")
        }
        let decoder = JSONDecoder()
        var defs: [CustomModuleDef] = []
        if let list = try? decoder.decode([CustomModuleDef].self, from: data) {
            defs = list
        } else if let single = try? decoder.decode(CustomModuleDef.self, from: data) {
            defs = [single]
        } else {
            return ([], "JSON 解析失败，请确认粘贴的是导出的完整规则")
        }
        if defs.isEmpty { return ([], "JSON 里没有规则") }
        for def in defs {
            if let error = def.validationError {
                return ([], "规则「\(def.name.isEmpty ? "未命名" : def.name)」不合法：\(error)")
            }
        }
        return (defs, nil)
    }
}

extension CustomModuleDef {
    enum CodingKeys: String, CodingKey {
        case id, name, bundleID, relativePath, format, keyPath, valueType, onValue, offValue, freeze
    }

    /// 宽容解码：手写/手改的 JSON 缺字段时用默认值，不要求写全所有键。
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? UUID().uuidString
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        bundleID = try c.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
        relativePath = try c.decodeIfPresent(String.self, forKey: .relativePath) ?? ""
        format = try c.decodeIfPresent(CustomFormat.self, forKey: .format) ?? .plist
        keyPath = try c.decodeIfPresent(String.self, forKey: .keyPath) ?? ""
        valueType = try c.decodeIfPresent(CustomValueType.self, forKey: .valueType) ?? .bool
        onValue = try c.decodeIfPresent(String.self, forKey: .onValue) ?? "true"
        offValue = try c.decodeIfPresent(String.self, forKey: .offValue) ?? "false"
        freeze = try c.decodeIfPresent(Bool.self, forKey: .freeze) ?? false
    }
}

// MARK: - 自定义应用图标

struct CustomModuleIcon: View {
    var size: CGFloat = 46

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.225, style: .continuous)
                .fill(LinearGradient(
                    colors: [Color(red: 0.45, green: 0.55, blue: 1.0),
                             Color(red: 0.55, green: 0.35, blue: 0.95)],
                    startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: "puzzlepiece.extension.fill")
                .font(.system(size: size * 0.42, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

// MARK: - 编辑器（新增 / 编辑）

struct CustomModuleEditorView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var draft: CustomModuleDef
    private let isNew: Bool

    init(def: CustomModuleDef?) {
        _draft = State(initialValue: def ?? CustomModuleDef())
        isNew = def == nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("应用") {
                    TextField("名称，如：某应用", text: $draft.name)
                    TextField("Bundle ID，如：com.example.app", text: $draft.bundleID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    TextField("相对路径，如：Library/Preferences/com.example.app.plist",
                              text: $draft.relativePath, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Picker("文件格式", selection: $draft.format) {
                        ForEach(CustomFormat.allCases, id: \.self) { format in
                            Text(format.label).tag(format)
                        }
                    }
                    TextField("键路径（点分隔），如：feature.liquid_glass.enabled",
                              text: $draft.keyPath, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("配置文件")
                } footer: {
                    Text("路径相对于目标应用的数据容器，不要以 / 开头，不能包含 ..。键路径的中间段不存在时会自动创建。")
                }
                Section("开关值") {
                    Picker("值类型", selection: $draft.valueType) {
                        ForEach(CustomValueType.allCases, id: \.self) { type in
                            Text(type.label).tag(type)
                        }
                    }
                    TextField("开启值", text: $draft.onValue)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("关闭值", text: $draft.offValue)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("开启后锁定文件", isOn: $draft.freeze)
                }
                if let error = draft.validationError {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GlassTheme.background.ignoresSafeArea())
            .navigationTitle(isNew ? "添加自定义应用" : "编辑自定义应用")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        state.saveCustomModule(draft)
                        dismiss()
                    }
                    .disabled(draft.validationError != nil)
                }
            }
        }
    }
}

// MARK: - 导入

struct CustomModuleImportView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text)
                        .frame(minHeight: 180)
                        .font(.footnote.monospaced())
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button {
                        if let pasted = UIPasteboard.general.string {
                            text = pasted
                            error = nil
                        }
                    } label: {
                        Label("从剪贴板粘贴", systemImage: "doc.on.clipboard")
                    }
                } header: {
                    Text("粘贴规则 JSON")
                } footer: {
                    Text("支持单个规则或规则数组。与现有规则 id 冲突时会自动生成新 id，不会覆盖。")
                }
                if let error {
                    Section {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(GlassTheme.background.ignoresSafeArea())
            .navigationTitle("导入规则")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("导入") {
                        let (defs, parseError) = CustomModuleDef.parseImport(text)
                        if let parseError {
                            error = parseError
                        } else {
                            state.importCustomModules(defs)
                            dismiss()
                        }
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

// MARK: - 详情页

struct CustomModuleDetailView: View {
    @EnvironmentObject private var state: AppState
    @Environment(\.dismiss) private var dismiss
    let defID: String
    @State private var isOn = false
    @State private var showEditor = false
    @State private var showDeleteConfirm = false
    @State private var copied = false

    private var def: CustomModuleDef? { state.customModules.first { $0.id == defID } }
    private var running: Bool { state.running.contains("custom-\(defID)") }
    private var outcome: OperationOutcome? { state.outcomes["custom-\(defID)"] }
    private var logText: String { state.logs["custom-\(defID)"] ?? "" }

    var body: some View {
        Group {
            if let def {
                Form {
                    Section {
                        HStack(spacing: 14) {
                            CustomModuleIcon(size: 48)
                            Text("请先完全退出\(def.name)，设置后再重新打开。")
                                .font(.subheadline)
                        }
                        Toggle("开启", isOn: Binding(
                            get: { isOn },
                            set: { newValue in setSwitch(newValue, def: def) }
                        ))
                        .disabled(running)
                        Button {
                            state.runCustom(def, action: .inspect)
                        } label: {
                            Label("检查当前状态", systemImage: "magnifyingglass")
                        }
                        .disabled(running)
                        Button(role: .destructive) {
                            state.runCustom(def, action: .restore)
                        } label: {
                            Label("还原原始配置", systemImage: "arrow.uturn.backward")
                        }
                        .disabled(running)
                    } footer: {
                        Text("关闭时优先恢复首次修改前的原始配置；没有备份时写入关闭值。\(def.freeze ? "开启后会锁定配置文件，还原时解锁。" : "")")
                    }

                    if let outcome {
                        Section {
                            VStack(alignment: .leading, spacing: 8) {
                                Label {
                                    Text(outcome.ok ? "操作成功" : "操作未完成").font(.headline)
                                } icon: {
                                    Image(systemName: outcome.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                        .foregroundStyle(outcome.ok ? Color.green : Color.orange)
                                }
                                Text(outcome.message).font(.subheadline).textSelection(.enabled)
                                Text(outcome.date, style: .time).font(.footnote).foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    Section("规则") {
                        ruleRow("Bundle ID", def.bundleID)
                        ruleRow("配置文件", def.relativePath)
                        ruleRow("格式", def.format.label)
                        ruleRow("键路径", def.keyPath)
                        ruleRow("值类型", def.valueType.label)
                        ruleRow("开启值 / 关闭值", "\(def.onValue) / \(def.offValue)")
                        ruleRow("锁定文件", def.freeze ? "是" : "否")
                    }

                    Section {
                        Button {
                            UIPasteboard.general.string = def.exportJSON
                            copied = true
                        } label: {
                            Label(copied ? "已复制到剪贴板" : "导出规则（复制 JSON）",
                                  systemImage: copied ? "checkmark" : "doc.on.doc")
                        }
                        ShareLink(item: def.exportJSON) {
                            Label("分享规则", systemImage: "square.and.arrow.up")
                        }
                        Button {
                            showEditor = true
                        } label: {
                            Label("编辑规则", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            showDeleteConfirm = true
                        } label: {
                            Label("删除自定义应用", systemImage: "trash")
                        }
                    }

                    if !logText.isEmpty {
                        Section {
                            DisclosureGroup("操作日志") {
                                Text(logText)
                                    .font(.footnote.monospaced())
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(GlassTheme.background.ignoresSafeArea())
                .navigationTitle(def.name)
                .navigationBarTitleDisplayMode(.inline)
                .onAppear {
                    isOn = state.enabledStates[def.stateKey]
                        ?? UserDefaults.standard.bool(forKey: "ZBEnabled_\(def.stateKey)")
                    state.runCustom(def, action: .inspect)
                }
                .onChange(of: state.enabledStates[def.stateKey]) { _, newValue in
                    if let newValue { isOn = newValue }
                }
                .sheet(isPresented: $showEditor) {
                    CustomModuleEditorView(def: def)
                }
                .confirmationDialog("删除「\(def.name)」？", isPresented: $showDeleteConfirm,
                                    titleVisibility: .visible) {
                    Button("删除规则", role: .destructive) {
                        state.deleteCustomModule(def)
                        dismiss()
                    }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("只删除本工具里的规则，不会还原目标应用的配置。如需还原，请先点「还原原始配置」。")
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        if running { ProgressView() }
                    }
                }
            } else {
                ContentUnavailableView("规则已删除", systemImage: "trash")
            }
        }
    }

    private func ruleRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .top) {
            Text(label).foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .multilineTextAlignment(.trailing)
                .textSelection(.enabled)
        }
        .font(.subheadline)
    }

    private func setSwitch(_ on: Bool, def: CustomModuleDef) {
        guard !running else { return }
        let prev = isOn
        isOn = on
        state.setCustomToggle(def, on: on) { ok in
            if !ok { isOn = prev }
        }
    }
}
