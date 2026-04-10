import SwiftUI
import UIKit

struct LoginView: View {
    @EnvironmentObject private var appState: AppState

    @State private var serverURL = ""
    @State private var email = ""
    @State private var password = ""
    @State private var deviceName = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showAdvanced = false

    @FocusState private var focusedField: Field?

    private enum Field: Hashable {
        case server, email, password, device
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 32) {
                    headerSection
                    formSection
                    loginButton
                }
                .padding(.horizontal, 24)
                .padding(.top, 40)
            }
            .navigationTitle("QuickDrop")
            .navigationBarTitleDisplayMode(.large)
            .onAppear {
                if deviceName.isEmpty {
                    deviceName = UIDevice.current.name
                }
            }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        VStack(spacing: 12) {
            Image(systemName: "arrow.up.doc.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
            Text("Sign in to sync your photos and videos")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var formSection: some View {
        VStack(spacing: 16) {
            DisclosureGroup("Server", isExpanded: $showAdvanced) {
                TextField("https://your-server.com", text: $serverURL)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .focused($focusedField, equals: .server)
                    .padding(.top, 8)
            }
            .tint(.secondary)

            VStack(spacing: 12) {
                TextField("Email", text: $email)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.emailAddress)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .keyboardType(.emailAddress)
                    .focused($focusedField, equals: .email)

                SecureField("Password", text: $password)
                    .textFieldStyle(.roundedBorder)
                    .textContentType(.password)
                    .focused($focusedField, equals: .password)

                TextField("Device Name", text: $deviceName)
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedField, equals: .device)
            }

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var loginButton: some View {
        Button(action: performLogin) {
            Group {
                if isLoading {
                    ProgressView()
                        .tint(.white)
                } else {
                    Text("Sign In")
                        .fontWeight(.semibold)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 22)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(isLoading || !isFormValid)
    }

    // MARK: - Actions

    private var isFormValid: Bool {
        !email.trimmingCharacters(in: .whitespaces).isEmpty
        && !password.isEmpty
        && !deviceName.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private func performLogin() {
        guard isFormValid else { return }
        errorMessage = nil
        isLoading = true

        let urlString = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: urlString.isEmpty ? "https://quickdrop.example.com" : urlString),
              url.scheme != nil else {
            errorMessage = "Please enter a valid server URL."
            isLoading = false
            return
        }

        Task {
            do {
                try await appState.login(
                    serverURL: url,
                    email: email.trimmingCharacters(in: .whitespaces),
                    password: password,
                    deviceName: deviceName.trimmingCharacters(in: .whitespaces)
                )
            } catch {
                errorMessage = error.localizedDescription
            }
            isLoading = false
        }
    }
}

#Preview {
    LoginView()
        .environmentObject(AppState())
}
