// SPDX-License-Identifier: AGPL-3.0-or-later
// Copyright (c) 2026 Sylvode LLC
import Testing
import AppData
@testable import FeatureContacts

@MainActor
struct ContactListSubtitleTests {
    @Test func listNeverShowsTheInternalId() {
        let byId = ContactRecord(id: "principal-TFnWY-i_5b2tK", displayName: "Alice", subtitle: "principal-TFnWY-i_5b2tK")
        #expect(ContactsScreen.listSubtitle(byId).isEmpty)
        let named = ContactRecord(id: "principal-x", displayName: "Alice", subtitle: "Research lead")
        #expect(ContactsScreen.listSubtitle(named) == "Research lead")
    }
}
