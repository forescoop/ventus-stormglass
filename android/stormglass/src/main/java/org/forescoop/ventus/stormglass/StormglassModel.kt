package org.forescoop.ventus.stormglass

import java.util.Locale

data class StormglassModel(val id: String, val name: String, val provider: String) {
    val summary: String? get() = summary(id)

    companion object {
        val catalog = listOf(
            StormglassModel("stormglass", "Stormglass", "Stormglass"),
        )

        val defaultModels = catalog.map { it.id }

        val summaries: Map<String, Map<String, String>> = mapOf(
            "en" to mapOf(
                "stormglass" to "Stormglass hourly forecast with wind, waves and wind waves. It picks the best model for each place.",
            ),
            "es" to mapOf(
                "stormglass" to "Pronóstico horario de Stormglass con viento, olas y mar de viento. Elige el mejor modelo para cada lugar.",
            ),
            "de" to mapOf(
                "stormglass" to "Stündliche Vorhersage von Stormglass mit Wind, Wellen und Windsee. Wählt für jeden Ort das beste Modell.",
            ),
            "fr" to mapOf(
                "stormglass" to "Prévisions horaires de Stormglass avec vent, vagues et mer du vent. Choisit le meilleur modèle pour chaque lieu.",
            ),
            "pt" to mapOf(
                "stormglass" to "Previsão horária da Stormglass com vento, ondas e mar de vento. Escolhe o melhor modelo para cada lugar.",
            ),
        )

        fun summary(id: String, language: String = Locale.getDefault().language): String? =
            summaries[language]?.get(id) ?: summaries["en"]?.get(id)

        fun model(id: String): StormglassModel? = catalog.firstOrNull { it.id == id }
    }
}
