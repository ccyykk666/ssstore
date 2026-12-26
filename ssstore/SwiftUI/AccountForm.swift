import SwiftUI

struct AccountForm: View {
    @ObservedObject var page: NativeAddAccount
    @Environment(\.dismiss) private var dismiss
    @State private var reveal = false
    @FocusState private var focus: Field?
    private enum Field { case email, password, code }

    var body: some View {
        Form {
            Section {
                TextField("邮箱（Apple ID）", text: $page.email)
                    .textContentType(.username).keyboardType(.emailAddress)
                    .focused($focus, equals: .email).disabled(page.lockedEmail)
                    .submitLabel(.next).onSubmit { focus = .password }
                if !page.useSavedPassword {
                    HStack {
                        Group {
                            if reveal { TextField("密码", text: $page.password) }
                            else { SecureField("密码", text: $page.password) }
                        }
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.done).onSubmit { submit() }
                        Button(reveal ? "隐藏密码" : "显示密码", systemImage: reveal ? "eye.slash" : "eye") {
                            reveal.toggle()
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
                if page.needsCode {
                    TextField("验证码", text: $page.code).textContentType(.oneTimeCode)
                        .keyboardType(.numberPad).focused($focus, equals: .code).onSubmit { submit() }
                }
            }
            .disabled(page.working)
            if page.working { ProgressView("正在验证账户…") }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .interactiveDismissDisabled(page.working)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }.disabled(page.working)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("确认") { submit() }
                    .disabled(page.working || page.email.isEmpty || (!page.useSavedPassword && page.password.isEmpty)
                              || (page.needsCode && page.code.isEmpty))
            }
        }
        .onAppear { page.close = { dismiss() } }
        .onDisappear { page.close = nil }
        .onChange(of: page.email) { _, _ in if !page.working { page.resetVerification() } }
        .onChange(of: page.password) { _, _ in if !page.working { page.resetVerification() } }
        .onChange(of: page.needsCode) { _, needed in if needed { focus = .code } }
    }
    private func submit() {
        focus = nil
        page.authenticate()
    }
}

struct InstallationScreen: View {
    @ObservedObject var page: NativeInstall
    var body: some View {
        Form {
            Section {
                Text(page.status)
                if page.working {
                    ProgressView(value: page.progress) {
                        Text(page.progress, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                    }
                    if let notice = page.model.installationBackgroundNotice {
                        Text(notice).foregroundStyle(.secondary)
                    }
                }
            }
            if page.failed { Button("重试") { page.start() } }
        }
        .interactiveDismissDisabled(page.working)
    }
}
