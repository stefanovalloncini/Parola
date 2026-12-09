import Foundation
import ParolaCore

extension AppModel {
    func chooseModelToAdd() {
        Task {
            let message = String(localized: "Choose a WhisperKit model folder")
            guard let folder = await filePicker.chooseFolder(message: message) else { return }
            addModel(from: folder)
        }
    }

    /// Copies off the main thread: the pane shows a spinner meanwhile and the check's sentence if the folder can't run.
    @discardableResult
    func addModel(from folder: URL, in store: ModelStore = .shared) -> Task<Void, Never>? {
        guard !isAddingModel else { return nil }
        isAddingModel = true
        addModelProblem = nil
        return Task { [weak self] in
            var failure: (any Error)?
            do {
                _ = try await AppModel.offMainIO { try store.addModel(from: folder) }
            } catch {
                failure = error
            }
            guard let self else { return }
            self.isAddingModel = false
            self.addModelProblem = failure.map { Self.addedModelMessage(for: $0) }
            self.refreshModelList()
        }
    }

    /// Moves the folder to the Trash after freeing the model, as Delete frees a downloaded one.
    @discardableResult
    func removeAddedModel(_ name: String, in store: ModelStore = .shared) -> Task<Void, Never>? {
        guard !isDeletingModel(name) else { return nil }
        modelsBeingDeleted.insert(name)
        return Task { [weak self] in
            await self?.modelResidency.free(name)
            var failure: (any Error)?
            do {
                try await AppModel.offMainIO { try store.removeAddedModel(named: name) }
            } catch {
                failure = error
            }
            guard let self else { return }
            self.modelsBeingDeleted.remove(name)
            self.refreshModelList()
            if let failure {
                self.modelActionError = String(localized: "Could not remove \(name): \(FailureText.message(for: failure))")
            }
        }
    }

    nonisolated static func isAddedModel(_ name: String) -> Bool {
        ModelCatalog.variant(id: name)?.category == .added
    }

    nonisolated static func addedModelMessage(for error: any Error, bundle: Bundle = .main) -> String {
        guard let problem = error as? AddedModelProblem else { return FailureText.message(for: error, bundle: bundle) }
        return addedModelText(problem, bundle: bundle)
    }

    nonisolated static func addedModelFailureMessage(for error: any Error, bundle: Bundle = .main) -> String? {
        if let problem = error as? AddedModelProblem { return addedModelText(problem, bundle: bundle) }
        guard case ParolaError.modelLoadFailed(let name, _) = error, isAddedModel(name) else { return nil }
        return String(localized: "Parola couldn't load \(name). The files in its folder may be damaged or not a WhisperKit model.", bundle: bundle)
    }

    nonisolated static func addedModelText(_ problem: AddedModelProblem, bundle: Bundle = .main) -> String {
        switch problem {
        case .notAFolder:
            return String(localized: "Choose a folder that holds a WhisperKit model.", bundle: bundle)
        case .missingBundle(let file):
            return String(localized: "The folder has no \(file), so it isn't a WhisperKit model Parola can run.", bundle: bundle)
        case .incompleteBundle(let file):
            return String(localized: "\(file) is only partly there, so copy the model folder again and add the new copy.", bundle: bundle)
        case .missingTokenizer(let file):
            return String(localized: "The folder has no \(file), so copy it from where the model came from next to its other files and add it again.", bundle: bundle)
        case .unreadableTokenizer(let file):
            return String(localized: "\(file) in the model's folder doesn't load, so copy it again from where the model came from.", bundle: bundle)
        case .catalogName(let name):
            return String(localized: "Parola already has a model named \(name), so rename the folder and add it again.", bundle: bundle)
        case .nameInUse(let name):
            return String(localized: "You already added a model named \(name), so rename the folder or remove that model first.", bundle: bundle)
        }
    }
}

extension ModelCategory {
    /// The heading a model list shows over the category, in the interface language.
    var title: String {
        switch self {
        case .recommended: return String(localized: "Recommended")
        case .fastest: return String(localized: "Fastest")
        case .mostAccurate: return String(localized: "Highest accuracy")
        case .compact: return String(localized: "Smallest")
        case .specialized: return String(localized: "Specialized")
        case .added: return String(localized: "Added by you")
        }
    }
}
