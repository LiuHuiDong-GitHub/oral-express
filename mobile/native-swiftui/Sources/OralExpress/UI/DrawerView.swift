//  DrawerView.swift
//  侧边抽屉：288px，背景 #1c1814，结构与 src/index.html 的 aside#drawer 一致。
//  「删除用户」「下一阶段」按原版 SHOW_ADVANCED_BUTTONS = false 保持隐藏。

import SwiftUI

struct DrawerView: View {
    @ObservedObject var model: AppModel
    let isPhone: Bool

    @State private var showAddForm = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("用户")
                .font(.system(size: 12))
                .tracking(1.9)
                .foregroundStyle(Color(red: 0.471, green: 0.443, blue: 0.424))
                .padding(.top, 24)
                .padding(.bottom, 16)

            ScrollView {
                VStack(spacing: 6) {
                    ForEach(model.state.users) { user in
                        userRow(user)
                    }
                }
            }
            .frame(maxHeight: 240)
            .fixedSize(horizontal: false, vertical: true)

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showAddForm.toggle()
                }
                if showAddForm {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { nameFocused = true }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                    Text("添加用户")
                        .font(.system(size: 14))
                }
                .foregroundStyle(Color(red: 0.961, green: 0.961, blue: 0.957))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
            }
            .padding(.top, 12)

            if showAddForm {
                VStack(spacing: 8) {
                    TextField("输入用户名", text: $newName)
                        .textFieldStyle(.plain)
                        .font(.system(size: 14))
                        .foregroundStyle(.white)
                        .tint(Color(red: 0.376, green: 0.647, blue: 0.980))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.3))
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit(saveUser)

                    Button(action: saveUser) {
                        Text("保存并开始练习")
                            .font(.system(size: 14))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(Color(0x2563EB))
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                }
                .padding(.top, 12)
            }

            Button {
                model.exportMarkdown()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.down.to.line")
                        .font(.system(size: 13, weight: .semibold))
                    Text(model.phase == .listening ? "下载 12000 句听力 .md" : "下载 20000 句 .md")
                        .font(.system(size: 14))
                }
                .foregroundStyle(Color(red: 0.961, green: 0.961, blue: 0.957))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
            }
            .padding(.top, 12)

            Button {
                model.deleteCurrentUser()
                if model.currentUser == nil { model.showDrawer = false }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "trash")
                        .font(.system(size: 13, weight: .semibold))
                    Text("删除当前用户")
                        .font(.system(size: 14))
                }
                .foregroundStyle(Color(red: 0.937, green: 0.333, blue: 0.314))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
            }
            .disabled(model.currentUser == nil)
            .padding(.top, 12)

            Button {
                model.manualSync()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "icloud")
                        .font(.system(size: 13, weight: .semibold))
                    Text(model.cloudStatusText)
                        .font(.system(size: 14))
                }
                .foregroundStyle(Color(red: 0.961, green: 0.961, blue: 0.957))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color.white.opacity(0.05))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.1), lineWidth: 1))
            }
            .padding(.top, 12)
            .accessibilityHint("点击手动同步")

            Button {
                model.togglePhase()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 13, weight: .semibold))
                    Text("下一阶段")
                        .font(.system(size: 14))
                }
                .foregroundStyle(Color(red: 0.376, green: 0.647, blue: 0.980))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(Color(red: 0.376, green: 0.647, blue: 0.980).opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .stroke(Color(red: 0.376, green: 0.647, blue: 0.980).opacity(0.35), lineWidth: 1))
            }
            .padding(.top, 12)

            Spacer(minLength: 20)
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func userRow(_ user: User) -> some View {
        let active = user.id == model.state.currentUserId
        let done = user.phase == "listening" ? user.listenCompleted.count : user.completed.count
        let total = user.phase == "listening" ? AppModel.totalListen : AppModel.totalOral

        return Button {
            model.switchUser(user.id)
        } label: {
            HStack {
                HStack(spacing: 8) {
                    Text(String(user.name.prefix(1)))
                        .font(.system(size: 12))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(Color.avatarColor(for: user.name))
                        .clipShape(Circle())
                    Text(user.name)
                        .font(.system(size: 14))
                        .foregroundStyle(Color(red: 0.961, green: 0.961, blue: 0.957))
                }
                Spacer(minLength: 8)
                Text("\(done)/\(total)")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(red: 0.471, green: 0.443, blue: 0.424))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(active ? Color.white.opacity(0.1) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
    }

    private func saveUser() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        model.addUser(name)
        newName = ""
        showAddForm = false
        nameFocused = false
    }
}

// MARK: - 创建账号页（等价原版 #setup）

struct SetupView: View {
    @ObservedObject var model: AppModel
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("创建你的练习账号")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.ink)
            Text("本地保存进度，可随时切换给其他人继续练。")
                .font(.system(size: 14))
                .foregroundStyle(Color(red: 0.471, green: 0.443, blue: 0.424))
                .padding(.top, 4)

            TextField("例如：小刘", text: $name)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
                .foregroundStyle(Color.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Color.white)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(red: 0.839, green: 0.828, blue: 0.816), lineWidth: 1))
                .focused($focused)
                .submitLabel(.go)
                .onSubmit(start)
                .padding(.top, 16)

            Button(action: start) {
                Text("开始练习")
                    .font(.system(size: 14))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(name.trimmingCharacters(in: .whitespaces).isEmpty
                                ? Color(0x2563EB).opacity(0.45)
                                : Color(0x2563EB))
                    .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            .padding(.top, 16)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .background(Color.paper)
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .shadow(color: .black.opacity(0.18), radius: 20, y: 20)
        .padding(.horizontal, 24)
        .presentationDetents([.height(320)])
        .presentationBackground(Color.black.opacity(0.3))
        .onAppear { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { focused = true } }
    }

    private func start() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        model.addUser(trimmed)
        model.showSetup = false
        focused = false
    }
}
