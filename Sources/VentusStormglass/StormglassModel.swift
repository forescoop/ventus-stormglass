import Foundation
import Ventus

public struct StormglassModel: Sendable, Equatable {
    public let id: String
    public let name: String
    public let provider: String

    public var summary: String? { Self.summary(id: id) }

    public static var currentLanguage: String {
        String((AppLanguageStore.currentLocale.language.languageCode?.identifier ?? "en").prefix(2))
    }

    public static func summary(id: String, language: String = currentLanguage) -> String? {
        summaries[language]?[id] ?? summaries["en"]?[id]
    }

    public static let summaries: [String: [String: String]] = [
        "en": [
            "stormglass": "Stormglass hourly forecast with wind, waves and wind waves. It picks the best model for each place.",
        ],
        "es": [
            "stormglass": "Pronóstico horario de Stormglass con viento, olas y mar de viento. Elige el mejor modelo para cada lugar.",
        ],
        "de": [
            "stormglass": "Stündliche Vorhersage von Stormglass mit Wind, Wellen und Windsee. Wählt für jeden Ort das beste Modell.",
        ],
        "fr": [
            "stormglass": "Prévisions horaires de Stormglass avec vent, vagues et mer du vent. Choisit le meilleur modèle pour chaque lieu.",
        ],
        "pt": [
            "stormglass": "Previsão horária da Stormglass com vento, ondas e mar de vento. Escolhe o melhor modelo para cada lugar.",
        ],
    ]

    public static let catalog: [StormglassModel] = [
        StormglassModel(id: "stormglass", name: "Stormglass", provider: "Stormglass"),
    ]

    public static let defaultModels = catalog.map(\.id)

    public static func model(id: String) -> StormglassModel? {
        catalog.first { $0.id == id }
    }
}
