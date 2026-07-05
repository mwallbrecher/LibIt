import SwiftUI

/// Onboarding. A Sign In / Create Account toggle drives the right AutoFill behaviour:
/// `.username` + `.newPassword` is what makes iOS offer "Create Strong Password" on sign-up;
/// `.password` is the plain login fill. On success the token lands in the shared Keychain
/// (via SupabaseManager) so the Share Extension can save (spec §14).
struct SignInView: View {
    enum Mode: String, CaseIterable { case signIn = "Sign In", signUp = "Create Account" }

    @EnvironmentObject var supa: SupabaseManager
    @State private var mode: Mode = .signUp
    @State private var email = ""
    @State private var password = ""
    @State private var error: String?
    @State private var info: String?
    @State private var busy = false
    @FocusState private var focus: Field?
    enum Field { case email, password }

    var body: some View {
        VStack(spacing: 24) {
            Spacer()

            VStack(spacing: 8) {
                Image(systemName: "bookmark.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(.tint)
                Text("LibIt").font(.largeTitle.bold())
                Text("Save Instagram spots — beautifully searchable.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            Picker("", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .onChange(of: mode) { _, _ in error = nil; info = nil }

            VStack(spacing: 12) {
                TextField("Email", text: $email)
                    .textContentType(.username)            // account identifier for AutoFill
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .focused($focus, equals: .email)
                    .submitLabel(.next)
                    .onSubmit { focus = .password }

                SecureField("Password", text: $password)
                    // .newPassword triggers "Create Strong Password"; .password = plain fill.
                    .textContentType(mode == .signUp ? .newPassword : .password)
                    .focused($focus, equals: .password)
                    .submitLabel(.go)
                    .onSubmit(authenticate)
            }
            .textFieldStyle(.roundedBorder)

            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if let info { Text(info).font(.footnote).foregroundStyle(.secondary) }

            Button(action: authenticate) {
                HStack {
                    if busy { ProgressView().tint(.white) }
                    Text(mode.rawValue).bold()
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(busy || email.isEmpty || password.isEmpty)

            Spacer()
        }
        .padding(24)
    }

    private func authenticate() {
        guard !email.isEmpty, !password.isEmpty else { return }
        busy = true; error = nil; info = nil
        Task {
            do {
                if mode == .signUp {
                    try await supa.signUp(email: email, password: password)
                    // If email confirmation is on, there's no session yet.
                    if !supa.isSignedIn {
                        info = "Check your email to confirm, then sign in."
                        mode = .signIn
                    }
                } else {
                    try await supa.signIn(email: email, password: password)
                }
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
