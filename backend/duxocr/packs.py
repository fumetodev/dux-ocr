"""Optional script packs: PP-OCRv5 mobile language recognisers for scripts PP-OCRv6 small lacks.

name -> (Hugging Face repo, label, languages)
"""

PACKS = {
    "cyrillic": ("PaddlePaddle/cyrillic_PP-OCRv5_mobile_rec_safetensors", "Cyrillic", "Russian, Ukrainian, Belarusian, Bulgarian, Serbian, Mongolian, Kazakh, ..."),
    "eslav": ("PaddlePaddle/eslav_PP-OCRv5_mobile_rec_safetensors", "East Slavic", "Russian, Ukrainian, Belarusian (+ English)"),
    "korean": ("PaddlePaddle/korean_PP-OCRv5_mobile_rec_safetensors", "Korean", "Korean (+ English)"),
    "latin": ("PaddlePaddle/latin_PP-OCRv5_mobile_rec_safetensors", "Latin (extended)", "French, German, Spanish, Polish, Czech, Turkish, ... (no CJK)"),
    "arabic": ("PaddlePaddle/arabic_PP-OCRv5_mobile_rec_safetensors", "Arabic", "Arabic, Persian, Urdu, Uyghur, Kurdish"),
    "devanagari": ("PaddlePaddle/devanagari_PP-OCRv5_mobile_rec_safetensors", "Devanagari", "Hindi, Marathi, Nepali, Sanskrit, ..."),
    "th": ("PaddlePaddle/th_PP-OCRv5_mobile_rec_safetensors", "Thai", "Thai"),
    "el": ("PaddlePaddle/el_PP-OCRv5_mobile_rec_safetensors", "Greek", "Greek"),
    "ta": ("PaddlePaddle/ta_PP-OCRv5_mobile_rec_safetensors", "Tamil", "Tamil"),
    "te": ("PaddlePaddle/te_PP-OCRv5_mobile_rec_safetensors", "Telugu", "Telugu"),
}
