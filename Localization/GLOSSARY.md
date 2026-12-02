# AlphaSUB Localization Glossary

Canonical terminology reference for AlphaSUB translations. Consult this before translating any technical term. Languages: English (source), French (fr), German (de), Dutch (nl), Spanish (es), Portuguese (pt), Italian (it).

## Policy

- **Proper nouns and acronyms stay untranslated** in all languages: Whisper, DeckLink, EBU STL, TTML, DCP, PAL, NTSC, SDI, HDMI, NDF, DF, SDH, CPS, CPL, SRT, SubRip, IMSC, ASS, FCPXML, SCC, CEA-608, DLP, DCDM, CineCanvas, InterOp, SMPTE, ProRes, H.264, H.265, HEVC, AVC, DNxHD, DNxHR, QuickTime, MPEG-4, MXF, MKV, AlphaSUB, Blackmagic, Apple, Homebrew, Anaconda, pyenv, HuggingFace, python.org, PyPI, Sparkle, Gitea, ffmpeg, ffprobe, MLX, mlx-lm, CoreML, WhisperX, WhisperKit, Parakeet, Gemma, Hy-MT2, Neural Engine.
- **Descriptive words are translated** per language. "Broadcast / Web", "film", "Editorial", "Digital Cinema", "on-device", etc.
- **SDH speaker labels** (`SPEAKER 1`, `SPEAKER_00`) stay in English SDH convention.
- **"Baby Sync"** is a proprietary AlphaSUB feature name — keep as proper noun in all languages.

## Core UI terms

> **Cue.** The row below was corrected on 2026-08-09 to match what the app has
> always shipped. It previously read *Sous-titre (entr.) / Untertitel-Eintrag /
> Ondertitel-item / Entrada / Entrada / Riquadro*, none of which appears in the
> string catalogue: across ~86 cue-bearing strings the shipped translations are
> unanimously **sous-titre / Untertitel / ondertitel / subtítulo / legenda /
> sottotitolo**. The distinction English draws between "subtitle" and "cue" is
> not drawn in these languages, and inventing a second term for it produced a
> glossary that contradicted every screen. Do not restore the old row.


| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| Subtitle | Sous-titre | Untertitel | Ondertitel | Subtítulo | Legenda | Sottotitolo |
| Track | Piste | Spur | Spoor | Pista | Faixa | Traccia |
| Cue | Sous-titre | Untertitel | Ondertitel | Subtítulo | Legenda | Sottotitolo |
| Frame Rate | Cadence | Bildrate | Beeldsnelheid | Velocidad de fotogramas | Taxa de fotogramas | Frequenza fotogrammi |
| Timebase | Base de temps | Zeitbasis | Tijdbasis | Base de tiempo | Base de tempo | Base temporale |
| Timecode | Timecode | Timecode | Timecode | Código de tiempo | Timecode | Timecode |
| Offset | Décalage | Versatz | Offset | Desplazamiento | Deslocamento | Offset |
| Spelling | Orthographe | Rechtschreibung | Spelling | Ortografía | Ortografia | Ortografia |
| Grammar | Grammaire | Grammatik | Grammatica | Gramática | Gramática | Grammatica |
| Layout | Mise en ligne | Layout | Lay-out | Diseño | Diagramação | Layout |
| Reel | Bobine | Akt | Akt | Bobina | Bobina | Rullo |
| Spectrogram | Spectrogramme | Spektrogramm | Spectrogram | Espectrograma | Espectrograma | Spettrogramma |
| Waveform | Forme d'onde | Wellenform | Golfvorm | Forma de onda | Forma de onda | Forma d'onda |
| Speech Regions | Zones de parole | Sprachbereiche | Spraakgebieden | Regiones de habla | Regiões de fala | Regioni di parlato |
| Speaker | Locuteur | Sprecher | Spreker | Locutor | Locutor | Parlante |
| Dialogue | Dialogue | Dialog | Dialoog | Diálogo | Diálogo | Dialogo |
| Forced Narrative | récit forcé | erzwungener Erzähler | gedwongen vertelling | narración forzada | narrativa forçada | narrazione forzata |
| Off-Screen | hors-champ | Off-Screen | off-screen | fuera de campo | fora de campo | fuori campo |
| Clean Feed | Signal propre | Sauberes Signal | Schoon signaal | Señal limpia | Sinal limpo | Segnale pulito |
| Embed Audio | Intégrer l'audio | Audio einbetten | Audio insluiten | Incrustar audio | Incorporar áudio | Incorporare audio |
| Burned-in | incrustés | eingebrannt | ingebrand | grabados | gravados | incorporati |
| Preferences | Préférences | Einstellungen | Voorkeuren | Preferencias | Preferências | Preferenze |
| Import | Importer | Importieren | Importeren | Importar | Importar | Importa |
| Export | Exporter | Exportieren | Exporteren | Exportar | Exportar | Esporta |

## Format family names

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| Broadcast / Web | Diffusion / Web | Broadcast / Web | Uitzending / Web | Difusión / Web | Broadcast / Web | Broadcast / Web |
| Editorial | Éditorial | Redaktionell | Editorieel | Editorial | Editorial | Editoriale |
| Digital Cinema | Cinéma numérique | Digitales Kino | Digitale cinema | Cine digital | Cinema digital | Cinema digitale |
| Other | Autre | Sonstige | Overige | Otros | Outros | Altro |

## Menu titles

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| Playback | Lecture | Wiedergabe | Afspelen | Reproducción | Reprodução | Riproduzione |
| Video Output | Sortie vidéo | Videoausgang | Video-uitvoer | Salida de vídeo | Saída de vídeo | Uscita video |
| Subtitle | Sous-titre | Untertitel | Ondertitel | Subtítulo | Legenda | Sottotitolo |
| Format | Format | Format | Formaat | Formato | Formato | Formato |
| Assistant | Assistant | Assistent | Assistent | Asistente | Assistente | Assistente |
| Generate | Générer | Erzeugen | Genereren | Generar | Gerar | Genera |

## Frame rates (descriptive parts only — "fps", "NTSC", "PAL", "NDF", "DF" stay in English)

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| 23.976 fps (NTSC film) | 23,976 i/s (film NTSC) | 23,976 fps (NTSC Film) | 23,976 fps (NTSC film) | 23,976 fps (película NTSC) | 23,976 fps (filme NTSC) | 23,976 fps (film NTSC) |
| 24 fps (film) | 24 i/s (film) | 24 fps (Film) | 24 fps (film) | 24 fps (película) | 24 fps (filme) | 24 fps (film) |
| 25 fps (PAL) | 25 i/s (PAL) | 25 fps (PAL) | 25 fps (PAL) | 25 fps (PAL) | 25 fps (PAL) | 25 fps (PAL) |
| 29.97 fps NDF (NTSC) | 29,97 i/s NDF (NTSC) | 29,97 fps NDF (NTSC) | 29,97 fps NDF (NTSC) | 29,97 fps NDF (NTSC) | 29,97 fps NDF (NTSC) | 29,97 fps NDF (NTSC) |
| 29.97 fps DF (NTSC) | 29,97 i/s DF (NTSC) | 29,97 fps DF (NTSC) | 29,97 fps DF (NTSC) | 29,97 fps DF (NTSC) | 29,97 fps DF (NTSC) | 29,97 fps DF (NTSC) |

Note: "fps" stays in English (industry standard). The decimal separator follows the locale (`,` in fr/de/es/it/pt, `.` in nl). "film"/"película"/"filme" translates; "NTSC"/"PAL"/"NDF"/"DF" stay in English.

## AI / transcription terms

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| Whisper (on-device) | Whisper (sur l'appareil) | Whisper (auf dem Gerät) | Whisper (op apparaat) | Whisper (en el dispositivo) | Whisper (no dispositivo) | Whisper (sul dispositivo) |
| Transcription | Transcription | Transkription | Transcriptie | Transcripción | Transcrição | Trascrizione |
| Translation | Traduction | Übersetzung | Vertaling | Traducción | Tradução | Traduzione |
| Reformat | Remettre en forme | Neu formatieren | Herformatteren | Reformatear | Reformatar | Riformatta |
| Improve wording | Améliorer le texte | Wortwahl verbessern | Woordkeuze verbeteren | Mejorar la redacción | Melhorar a redação | Migliora la formulazione |
| Diarization | Diarisation | Diarisierung | Diarisering | Diarización | Diarização | Diarizzazione |
| Speech Recognition | Reconnaissance vocale | Spracherkennung | Spraakherkenning | Reconocimiento de voz | Reconhecimento de voz | Riconoscimento vocale |
| Model | Modèle | Modell | Model | Modelo | Modelo | Modello |
| Download | Télécharger | Herunterladen | Downloaden | Descargar | Baixar | Scarica |

## Issue categories

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| Spelling | Orthographe | Rechtschreibung | Spelling | Ortografía | Ortografia | Ortografia |
| Grammar | Grammaire | Grammatik | Grammatica | Gramática | Gramática | Grammatica |
| Line too long | Ligne trop longue | Zeile zu lang | Regel te lang | Línea demasiado larga | Linha demasiado longa | Riga troppo lunga |
| Too many lines | Trop de lignes | Zu viele Zeilen | Te veel regels | Demasiadas líneas | Linhas a mais | Troppe righe |
| Unbalanced lines | Lignes déséquilibrées | Unausgewogene Zeilen | Ongebalanceerde regels | Líneas desequilibradas | Linhas desequilibradas | Righe sbilanciate |
| Weak line break | Césure faible | Schwacher Zeilenumbruch | Zwakke regelafbreking | Salto de línea débil | Quebra de linha fraca | Interruzione di riga debole |
| Orphan word | Mot orphelin | Verwaistes Wort | Weeswoord | Palabra huérfana | Palavra órfã | Parola orfana |
| Overlap | Chevauchement | Überlappung | Overlap | Solapamiento | Sobreposição | Sovrapposizione |
| Gap too small | Intervalle trop court | Lücke zu klein | Tussenruimte te klein | Espacio demasiado pequeño | Espaço demasiado curto | Intervallo troppo breve |
| Too short | Trop court | Zu kurz | Te kort | Demasiado corto | Demasiado curto | Troppo breve |
| Too long | Trop long | Zu lang | Te lang | Demasiado largo | Demasiado longo | Troppo lungo |
| Reading speed | Vitesse de lecture | Lesegeschwindigkeit | Leessnelheid | Velocidad de lectura | Velocidade de leitura | Velocità di lettura |
| Forbidden character | Caractère interdit | Verbotenes Zeichen | Verboden teken | Carácter prohibido | Carácter proibido | Carattere vietato |
| Ellipsis continuation | Continuation par points de suspension | Auslassungspunkte-Fortsetzung | Weglatingsteken-voortzetting | Continuación con puntos suspensivos | Continuação por reticências | Continuazione con puntini di sospensione |
| Dialogue dash | Tiret de dialogue | Dialogstrich | Dialoogstreepje | Guión de diálogo | Traço de diálogo | Trattino di dialogo |

## SDH flags (label/description — the symbol field stays as-is)

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| Music | Musique | Musik | Muziek | Música | Música | Musica |
| Off-Screen | Hors-champ | Off-Screen | Off-screen | Fuera de campo | Fora de campo | Fuori campo |
| New Scene | Nouvelle scène | Neue Szene | Nieuwe scène | Nueva escena | Nova cena | Nuova scena |
| Forced | Forcé | Erzwungen | Gedwongen | Forzado | Forçado | Forzato |
| Speaker | Locuteur | Sprecher | Spreker | Locutor | Locutor | Parlante |

## Units

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| fps | i/s | fps | fps | fps | fps | fps |
| CPS (chars/sec) | CPS | CPS | CPS | CPS | CPS | CPS |
| CPL (chars/line) | CPL | CPL | CPL | CPL | CPL | CPL |
| frames | images | Bilder | frames | fotogramas | fotogramas | fotogrammi |
| seconds (abbr. "s") | s | s | s | s | s | s |
| GB | Go | GB | GB | GB | GB | GB |
| MB | Mo | MB | MB | MB | MB | MB |

Note: "Go"/"Mo" (French) vs "GB"/"MB" (everyone else). In practice, "GB"/"MB" is acceptable in French too — translator's choice. When in doubt, use the SI form (GB/MB) for consistency across languages.

## Update channel

| English | fr | de | nl | es | pt | it |
|---|---|---|---|---|---|---|
| Stable | Stable | Stabil | Stabiel | Estable | Estável | Stabile |
| Beta | Bêta | Beta | Beta | Beta | Beta | Beta |