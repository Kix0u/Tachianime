import Foundation
import SwiftUI

struct CategoryManagementView: View {
    @EnvironmentObject private var env: AppEnvironment
    @Environment(\.dismiss) private var dismiss
    @State private var newName = ""
    @State private var renameTarget: Category?
    @State private var renameText = ""
    @State private var deleteTarget: Category?
    @State private var errorMessage: String?
    @State private var showError = false

    private var accent: Color { Color(hex: env.settings.accentHex) }

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    TextField("Nom de la catégorie", text: $newName)
                        .textInputAutocapitalization(.words)
                        .submitLabel(.done)
                        .onSubmit { addCategory() }
                    Button("Ajouter") {
                        addCategory()
                    }
                    .font(.subheadline.weight(.semibold))
                    .disabled(newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            } header: {
                Text("Nouvelle catégorie")
            } footer: {
                Text("Les catégories organisent votre bibliothèque. La catégorie par défaut reçoit les nouveaux animés.")
            }

            Section {
                if env.library.categories.isEmpty {
                    Text("Aucune catégorie pour le moment.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(env.library.categories, id: \.id) { category in
                        categoryRow(category)
                    }
                    .onMove { offsets, destination in
                        moveCategories(from: offsets, to: destination)
                    }
                }
            } header: {
                Text("Catégories")
            } footer: {
                if env.library.categories.count > 1 {
                    Text("Touchez « Modifier » pour réorganiser les catégories par glisser-déposer.")
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(TachianimeBackground())
        .navigationTitle("Catégories")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Fermer") { dismiss() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if env.library.categories.count > 1 {
                    EditButton()
                }
            }
        }
        .alert("Renommer la catégorie", isPresented: renameAlertBinding) {
            TextField("Nom", text: $renameText)
            Button("Enregistrer") { commitRename() }
            Button("Annuler", role: .cancel) { renameTarget = nil }
        } message: {
            Text("Choisissez un nouveau nom pour cette catégorie.")
        }
        .alert("Erreur", isPresented: $showError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .confirmationDialog(
            "Supprimer la catégorie ?",
            isPresented: Binding(
                get: { deleteTarget != nil },
                set: { if !$0 { deleteTarget = nil } }
            ),
            titleVisibility: .visible,
            presenting: deleteTarget
        ) { category in
            Button("Supprimer « \(category.name) »", role: .destructive) {
                if let id = category.id {
                    deleteCategory(id)
                }
                deleteTarget = nil
            }
            Button("Annuler", role: .cancel) {
                deleteTarget = nil
            }
        } message: { _ in
            Text("Les animés de cette catégorie seront déplacés vers une autre catégorie et ne seront pas supprimés.")
        }
    }

    private var renameAlertBinding: Binding<Bool> {
        Binding(
            get: { renameTarget != nil },
            set: { isPresented in
                if !isPresented { renameTarget = nil }
            }
        )
    }

    @ViewBuilder
    private func categoryRow(_ category: Category) -> some View {
        HStack(spacing: 12) {
            Image(systemName: category.isDefault ? "star.fill" : "folder.fill")
                .foregroundStyle(category.isDefault ? Color.orange : accent)
                .frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(category.name)
                    .font(.body.weight(.medium))
                if category.isDefault {
                    Text("Catégorie par défaut")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("\(count(for: category))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.08), in: Capsule())

            Menu {
                Button {
                    renameTarget = category
                    renameText = category.name
                } label: {
                    Label("Renommer", systemImage: "pencil")
                }
                if !category.isDefault, let id = category.id {
                    Button {
                        setDefault(id)
                    } label: {
                        Label("Définir par défaut", systemImage: "star")
                    }
                    Button(role: .destructive) {
                        deleteTarget = category
                    } label: {
                        Label("Supprimer", systemImage: "trash")
                    }
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !category.isDefault, category.id != nil {
                Button(role: .destructive) {
                    deleteTarget = category
                } label: {
                    Label("Supprimer", systemImage: "trash")
                }
            }
        }
    }

    private func count(for category: Category) -> Int {
        guard let id = category.id else { return 0 }
        return env.library.entries.filter { $0.anime.categoryId == id }.count
    }

    private func addCategory() {
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        do {
            _ = try env.library.addCategory(name: name)
            newName = ""
            TachiHaptics.success()
        } catch {
            present(error)
        }
    }

    private func commitRename() {
        guard let target = renameTarget, let id = target.id else {
            renameTarget = nil
            return
        }
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        renameTarget = nil
        guard !name.isEmpty else { return }
        do {
            try env.library.renameCategory(id: id, name: name)
            TachiHaptics.selection()
        } catch {
            present(error)
        }
    }

    private func setDefault(_ id: Int64) {
        do {
            try env.library.setDefaultCategory(id: id)
            TachiHaptics.success()
        } catch {
            present(error)
        }
    }

    private func deleteCategory(_ id: Int64) {
        do {
            try env.library.deleteCategory(id: id)
            TachiHaptics.warning()
        } catch {
            present(error)
        }
    }

    private func moveCategories(from offsets: IndexSet, to destination: Int) {
        var ordered = env.library.categories
        ordered.move(fromOffsets: offsets, toOffset: destination)
        do {
            try env.library.reorderCategories(ordered)
            TachiHaptics.selection()
        } catch {
            present(error)
        }
    }

    private func present(_ error: Error) {
        errorMessage = error.localizedDescription
        showError = true
    }
}
