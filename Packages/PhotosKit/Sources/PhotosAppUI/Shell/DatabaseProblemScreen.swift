// SPDX-FileCopyrightText: 2026 Nextcloud GmbH and Nextcloud contributors
// SPDX-License-Identifier: MIT

import PhotosCore
import PhotosModel
import PhotosStore
import SwiftUI

/// In place of the main view when the account's database cannot be opened (SPEC §5.4.2): the user is signed in and the
/// photos on the server are fine, so it is not the login screen.
struct DatabaseProblemScreen: View {
    let problem: DatabaseProblem
    @Environment(AppModel.self) private var app
    @Environment(SessionModel.self) private var session

    private var otherAccounts: [Account] { app.accounts.filter { $0.id != session.account.id } }

    var body: some View {
        ContentUnavailableView {
            Label(DatabaseProblem.title, systemImage: problem == .diskFull ? "internaldrive" : "exclamationmark.triangle")
        } description: {
            Text(problem.explanation)
        } actions: {
            Button(DatabaseProblem.tryAgainLabel) { app.retryDatabase() }
                .buttonStyle(.borderedProminent)
            if problem.offersRebuild {
                Button(DatabaseProblem.rebuildLabel) { app.retryDatabase(rebuilding: true) }
            }
            // The other accounts have databases of their own.
            ForEach(otherAccounts) { (account: Account) in
                Button {
                    app.switchTo(account.id)
                } label: {
                    Text(
                        "Switch to \(account.displayName)", bundle: .module,
                        comment: "Button on the screen that says the library cannot be opened. The placeholder is another account's name.")
                }
                .buttonStyle(.borderless)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension View {
    /// Says once that the damaged database was replaced, and what was kept.
    func rebuiltDatabaseAlert(_ session: SessionModel) -> some View {
        let isPresented = Binding<Bool>(
            get: { session.rebuiltDatabase != nil }, set: { shown in if !shown { session.rebuiltDatabase = nil } })
        return alert(DatabaseRecovery.Outcome.title, isPresented: isPresented, presenting: session.rebuiltDatabase) { _ in
            Button(String(localized: "OK", bundle: .module), role: .cancel) {}
        } message: { outcome in
            Text(outcome.explanation)
        }
    }
}
