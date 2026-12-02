import Foundation

// MARK: - The covering email, in the recipient's language
//
// One struct of closures per language, filled from the same list of fields, so
// a missing sentence is a compile error rather than a paragraph that silently
// ships in English to a cinema in Lisbon. Nothing here is `String(localized:)`:
// the language is the RECIPIENT's, chosen per delivery, and the app's own
// interface language has no bearing on it.
//
// House style, kept deliberately flat across all seven: a projectionist reads
// this standing in a booth between shows. Short sentences, no marketing, and
// nothing asked of them beyond loading the keys — a KDM carries its own signer
// chain and needs no configuration at the far end.

extension KDMDelivery {

    struct Strings {
        /// What separates a label from its value. French sets a space before a
        /// colon; every other language here does not, and a French cinema
        /// reading "Fichier KDM:" has been sent something sloppy. The space is
        /// non-breaking so the colon cannot wrap onto the next line.
        var colon: String
        var greeting: String
        var subject: (_ title: String, _ screen: String) -> String
        var intro: (_ title: String) -> String

        var kdmFile: String
        var kdmFiles: String
        var composition: String
        var validity: String
        var targetServer: String

        var procedureHeading: String
        var stepIngest: String
        var stepCheckCPL: String
        var confirm: String
        var signoff: String
    }

    static func strings(for language: Language) -> Strings {
        switch language {
        case .en: return english
        case .fr: return french
        case .de: return german
        case .es: return spanish
        case .it: return italian
        case .nl: return dutch
        case .pt: return portuguese
        }
    }

    // MARK: English

    static let english = Strings(
        colon: ": ",
        greeting: "Hello,",
        subject: { title, screen in "KDM — \(title) — \(screen)" },
        intro: { title in
            "Please find attached the KDM (Key Delivery Message) for \(title)."
        },
        kdmFile: "KDM file",
        kdmFiles: "KDM files",
        composition: "Composition (CPL)",
        validity: "Validity window",
        targetServer: "Target server",
        procedureHeading: "Procedure:",
        stepIngest: "Ingest the KDM onto the projection server.",
        stepCheckCPL: "Check that the matching composition (CPL) is present.",
        confirm: "Please confirm receipt and successful loading.",
        signoff: "Best regards,")

    // MARK: French

    static let french = Strings(
        colon: "\u{00A0}: ",
        greeting: "Bonjour,",
        subject: { title, screen in "KDM — \(title) — \(screen)" },
        intro: { title in
            "Veuillez trouver ci-joint la KDM (Key Delivery Message) pour \(title)."
        },
        kdmFile: "Fichier KDM",
        kdmFiles: "Fichiers KDM",
        composition: "Composition (CPL)",
        validity: "Période de validité",
        targetServer: "Serveur destinataire",
        procedureHeading: "Procédure :",
        stepIngest: "Téléversez la KDM sur le serveur de projection (ingest).",
        stepCheckCPL: "Vérifiez que la composition (CPL) correspondante est bien présente.",
        confirm: "Merci de confirmer la bonne réception et le chargement.",
        signoff: "Cordialement,")

    // MARK: German

    static let german = Strings(
        colon: ": ",
        greeting: "Guten Tag,",
        subject: { title, screen in "KDM — \(title) — \(screen)" },
        intro: { title in
            "anbei finden Sie die KDM (Key Delivery Message) für \(title)."
        },
        kdmFile: "KDM-Datei",
        kdmFiles: "KDM-Dateien",
        composition: "Composition (CPL)",
        validity: "Gültigkeitszeitraum",
        targetServer: "Zielserver",
        procedureHeading: "Vorgehen:",
        stepIngest: "Laden Sie die KDM auf den Projektionsserver (Ingest).",
        stepCheckCPL: "Prüfen Sie, ob die zugehörige Composition (CPL) vorhanden ist.",
        confirm: "Bitte bestätigen Sie den Empfang und das erfolgreiche Laden.",
        signoff: "Mit freundlichen Grüßen,")

    // MARK: Spanish

    static let spanish = Strings(
        colon: ": ",
        greeting: "Hola:",
        subject: { title, screen in "KDM — \(title) — \(screen)" },
        intro: { title in
            "Adjuntamos la KDM (Key Delivery Message) para \(title)."
        },
        kdmFile: "Archivo KDM",
        kdmFiles: "Archivos KDM",
        composition: "Composición (CPL)",
        validity: "Período de validez",
        targetServer: "Servidor de destino",
        procedureHeading: "Procedimiento:",
        stepIngest: "Cargue la KDM en el servidor de proyección (ingest).",
        stepCheckCPL: "Compruebe que la composición (CPL) correspondiente está presente.",
        confirm: "Le rogamos que confirme la recepción y la carga.",
        signoff: "Un cordial saludo,")

    // MARK: Italian

    static let italian = Strings(
        colon: ": ",
        greeting: "Buongiorno,",
        subject: { title, screen in "KDM — \(title) — \(screen)" },
        intro: { title in
            "in allegato la KDM (Key Delivery Message) per \(title)."
        },
        kdmFile: "File KDM",
        kdmFiles: "File KDM",
        composition: "Composizione (CPL)",
        validity: "Periodo di validità",
        targetServer: "Server di destinazione",
        procedureHeading: "Procedura:",
        stepIngest: "Caricare la KDM sul server di proiezione (ingest).",
        stepCheckCPL: "Verificare che la composizione (CPL) corrispondente sia presente.",
        confirm: "Vi preghiamo di confermare la ricezione e il caricamento.",
        signoff: "Cordiali saluti,")

    // MARK: Dutch

    static let dutch = Strings(
        colon: ": ",
        greeting: "Beste,",
        subject: { title, screen in "KDM — \(title) — \(screen)" },
        intro: { title in
            "Hierbij de KDM (Key Delivery Message) voor \(title)."
        },
        kdmFile: "KDM-bestand",
        kdmFiles: "KDM-bestanden",
        composition: "Compositie (CPL)",
        validity: "Geldigheidsperiode",
        targetServer: "Doelserver",
        procedureHeading: "Procedure:",
        stepIngest: "Laad de KDM op de projectieserver (ingest).",
        stepCheckCPL: "Controleer of de bijbehorende compositie (CPL) aanwezig is.",
        confirm: "Graag een bevestiging van ontvangst en van het laden.",
        signoff: "Met vriendelijke groet,")

    // MARK: Portuguese

    static let portuguese = Strings(
        colon: ": ",
        greeting: "Olá,",
        subject: { title, screen in "KDM — \(title) — \(screen)" },
        intro: { title in
            "em anexo a KDM (Key Delivery Message) para \(title)."
        },
        kdmFile: "Ficheiro KDM",
        kdmFiles: "Ficheiros KDM",
        composition: "Composição (CPL)",
        validity: "Período de validade",
        targetServer: "Servidor de destino",
        procedureHeading: "Procedimento:",
        stepIngest: "Carregue a KDM no servidor de projeção (ingest).",
        stepCheckCPL: "Verifique se a composição (CPL) correspondente está presente.",
        confirm: "Agradecemos a confirmação da receção e do carregamento.",
        signoff: "Com os melhores cumprimentos,")
}
