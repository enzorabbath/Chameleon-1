import Foundation

/// User-visible text. English and Traditional Chinese come from the original SCLANG.INI.
/// The nine languages of the original LARGAN software (raw values = sections of chlang.ini).
enum Lang: String, CaseIterable {
    case english = "ENGLISH"
    case tradChinese = "TRAD_CHINESE"
    case japanese = "JAPANESE"
    case french = "FRENCH"
    case german = "GERMAN"
    case italian = "ITALIAN"
    case portuguese = "PORTUGUESE"
    case spanish = "SPANISH"
    case simpChinese = "SIMPLE_CHINESE"

    /// How the language list looked in the original Language window.
    var menuName: String {
        switch self {
        case .english: return "English"
        case .tradChinese: return "中文 (繁體)"
        case .japanese: return "日本語"
        case .french: return "Français"
        case .german: return "Deutsch"
        case .italian: return "Italiano"
        case .portuguese: return "Português"
        case .spanish: return "Español"
        case .simpChinese: return "中文 (简体)"
        }
    }
    var isCJK: Bool { self == .tradChinese || self == .simpChinese || self == .japanese }
}

enum L {
    static var lang: Lang {
        get {
            let v = UserDefaults.standard.string(forKey: "language") ?? ""
            if v == "CHINESE" { return .tradChinese }
            return Lang(rawValue: v) ?? .english
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "language")
            NotificationCenter.default.post(name: .languageChanged, object: nil)
        }
    }

    /// Original translation first, then this app's own extra strings, then English.
    static func t(_ key: String) -> String {
        if let s = LangTables.tables[lang.rawValue]?[key] { return s }
        if let s = extras[lang]?[key] { return s }
        if lang == .tradChinese, let s = zh[key] { return s }
        if let s = en[key] { return s }
        return LangTables.tables["ENGLISH"]?[key] ?? key
    }

    static func pageLabel(_ n: Int) -> String { t("page1") + "\(n)" + t("page2") }

    static let en: [String: String] = [
        "app": "LARGAN Chameleon",
        "photoTitle": "LARGAN Chameleon Digital Camera",
        "videoTitle": "LARGAN Chameleon Video Camera",
        "splash": "Dual Mode Camera",
        "snapshot": "Snapshot",
        "selectAll": "SelectAll",
        "unselectAll": "UnSelectAll",
        "exit": "Exit",
        "save": "Save",
        "browser": "Browser",
        "language": "Language",
        "share": "Share",
        "email": "E-mail",
        "create": "Create",
        "videoFormat": "Video Format",
        "videoSource": "Video Source",
        "rotate": "Rotate",
        "mirror": "Mirror",
        "record": "Record",
        "stop": "Stop",
        "page": "Page",
        "totalImages": "Total Images : ",
        "download": "Download : ",
        "transfer": "Transfer : ",
        "ready": "Device ready !",
        "notReady": "Device not ready !",
        "selectOne": "Should select one picture at least!",
        "transferDone": "Transfer Done!",
        "exitQuery": "Do you really want to exit?",
        "online": "Chameleon Digital Camera On-Line ! Launch Driver ?",
        "pcMode": "The camera is in PC (video) mode. The video window is open.",
        "plugIn": "Plug in the camera. Switch it ON for photos, or connect it while OFF for video.",
        "flashFull": "Out of flash space !",
        "snapFail": "Take Picture return failure",
        "saved": "Saved",
        "brightness": "Brightness",
        "contrast": "Contrast",
        "saturation": "Color",
        "default": "Default",
        "ok": "OK",
        "cancel": "Cancel",
        "yes": "Yes",
        "no": "No",
        "recording": "Recording",
        "fps": "fps",
        "classicLook": "Classic LARGAN Look",
        "macLook": "Mac Look",
        "openRaw": "Open Camera Files (.raw)…",
        "card": "Greeting Card…",
        "invitation": "Invitation…",
        "calendar": "Calendar…",
        "colorFix": "Automatic Color Correction (Webcam)",
        "photoLook": "Photo Look",
        "lookNatural": "Natural",
        "lookVivid": "Vivid",
        "lookFilm": "Warm Film",
        "lookBW": "Black & White",
        "lookUntouched": "Untouched 2001",
        "chooseFolder": "Save Here",
        "cardPrompt": "Greeting card message:",
        "inviteWhat": "What:",
        "inviteWhen": "When:",
        "inviteWhere": "Where:",
        "calendarMonth": "Month:",
        "youreInvited": "You're Invited!",
        "videoModeHint": "Video",
        "prefix": "Prefix:",
        "replace": "Replace",
        "replaceAll": "Replace All",
        "skip": "Skip",
        "images": "Images : ",
        "incomplete": "Incomplete : ",
        "noAnswer": "No answer from camera",
        "stillLoading": "The selected pictures are still loading. Try again in a moment.",
        "noPicture": "The selected pictures could not be read. Choose Camera > Reload Photos to try again.",
        "saveFailed": "Could not be saved : ",
        "notLoaded": "Not loaded, so not saved : ",
        "alreadySaved": "Already saved, skipped : ",
        "newSaved": "New, saved : ",
        "nothingNew": "No new pictures",
        "autoSave": "Save New Pictures Automatically",
        "loading": "Loading…",
        "retry": "Retry",
        "notRead": "Not read",
        "monitor": "Chameleon Monitor",
        "monitorAtLogin": "Start Chameleon Monitor at Login",
        "promptBefore": "Prompt before Execute",
        "parameter": " Parameter ",
        "hide": "Hide",
        "openApp": "Open LARGAN Chameleon",
        "quitMonitor": "Quit Chameleon Monitor",
        "monitorOn": "Chameleon Monitor is running in the menu bar. It will offer to open the app whenever the camera is plugged in.",
        "monitorOff": "Chameleon Monitor will no longer start at login.",
        "vExit": "Exit",
        "vSnapshot": "Snapshot",
        "page1": "Page",
        "page2": "",
        "rotateLeft": "Rotate Left",
        "rotateRight": "Rotate Right",
        "templates": "Frames, Cards & Fantasy",
        "tplTitle": "PhotoImpression Creations",
        "tplHint": "Drag to move your photo. Scroll or pinch to zoom.",
        "tpl_frames": "Frames",
        "tpl_cards": "Greeting Cards",
        "tpl_roleplay": "Fantasy: Role Play",
        "tpl_sports": "Fantasy: Sports",
        "tpl_timewarp": "Fantasy: Time Warp",
        "photo": "Photo",
        "reset": "Reset",
        "print": "Print…",
        "noTemplates": "The ArcSoft templates are not in this build. Run tools/make_templates.py on the ArcSoft Camera Suite CONTENTS folder, then build again.",
    ]

    /// Strings this Mac version adds, in the other languages.
    static let extras: [Lang: [String: String]] = [
        .tradChinese: ["loading": "載入中…", "retry": "重試", "rotateLeft": "向左旋轉", "rotateRight": "向右旋轉", "tpl_frames": "相框", "tpl_cards": "賀卡",
                       "photo": "相片", "reset": "重設", "print": "列印…"],
        .simpChinese: ["loading": "载入中…", "retry": "重试", "rotateLeft": "向左旋转", "rotateRight": "向右旋转", "tpl_frames": "相框", "tpl_cards": "贺卡",
                       "photo": "照片", "reset": "重设", "print": "打印…"],
        .japanese: ["loading": "読込中…", "retry": "再試行", "rotateLeft": "左に回転", "rotateRight": "右に回転", "tpl_frames": "フレーム",
                    "tpl_cards": "グリーティングカード", "photo": "写真", "reset": "リセット", "print": "印刷…"],
        .french: ["loading": "Chargement…", "retry": "Réessayer", "rotateLeft": "Pivoter à gauche", "rotateRight": "Pivoter à droite", "tpl_frames": "Cadres",
                  "tpl_cards": "Cartes de vœux", "photo": "Photo", "reset": "Réinitialiser", "print": "Imprimer…"],
        .german: ["loading": "Laden…", "retry": "Erneut", "rotateLeft": "Nach links drehen", "rotateRight": "Nach rechts drehen", "tpl_frames": "Rahmen",
                  "tpl_cards": "Grußkarten", "photo": "Foto", "reset": "Zurücksetzen", "print": "Drucken…"],
        .italian: ["loading": "Caricamento…", "retry": "Riprova", "rotateLeft": "Ruota a sinistra", "rotateRight": "Ruota a destra", "tpl_frames": "Cornici",
                   "tpl_cards": "Biglietti d'auguri", "photo": "Foto", "reset": "Ripristina", "print": "Stampa…"],
        .portuguese: ["loading": "A carregar…", "retry": "Repetir", "rotateLeft": "Girar à esquerda", "rotateRight": "Girar à direita", "tpl_frames": "Molduras",
                      "tpl_cards": "Cartões", "photo": "Foto", "reset": "Redefinir", "print": "Imprimir…"],
        .spanish: ["loading": "Cargando…", "retry": "Reintentar", "rotateLeft": "Girar a la izquierda", "rotateRight": "Girar a la derecha", "tpl_frames": "Marcos",
                   "tpl_cards": "Tarjetas", "photo": "Foto", "reset": "Restablecer", "print": "Imprimir…"],
    ]

    static let zh: [String: String] = [
        "app": "LARGAN Chameleon",
        "photoTitle": "LARGAN Chameleon 數碼相機",
        "videoTitle": "LARGAN Chameleon 視訊攝影機",
        "splash": "Dual Mode Camera",
        "snapshot": "拍照",
        "selectAll": "全選",
        "unselectAll": "全不選",
        "exit": "離開",
        "save": "儲存",
        "browser": "瀏覽",
        "language": "語系",
        "share": "分享",
        "email": "電子郵件",
        "create": "創作",
        "videoFormat": "視訊格式",
        "videoSource": "視訊來源",
        "rotate": "旋轉",
        "mirror": "鏡像",
        "record": "錄影",
        "stop": "停止",
        "page": "頁",
        "totalImages": "圖片張數 : ",
        "download": "正在下載 : ",
        "transfer": "正在傳送 : ",
        "ready": "裝置連線!",
        "notReady": "裝置中斷!",
        "selectOne": "至少應選擇一張照片!",
        "transferDone": "傳送完畢!",
        "exitQuery": "確定要離開嗎?",
        "saved": "已儲存",
        "brightness": "亮度",
        "contrast": "對比",
        "saturation": "色彩",
        "default": "預設",
        "ok": "確定",
        "cancel": "取消",
        "yes": "是",
        "no": "否",
        "recording": "錄影中",
    ]
}

extension Notification.Name {
    static let languageChanged = Notification.Name("ChameleonLanguageChanged")
    static let skinChanged = Notification.Name("ChameleonSkinChanged")
}

enum Skin: String {
    case classic, mac
    static var current: Skin {
        get { Skin(rawValue: UserDefaults.standard.string(forKey: "skin") ?? "") ?? .classic }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: "skin")
            NotificationCenter.default.post(name: .skinChanged, object: nil)
        }
    }
}

enum Prefs {
    static var colorFix: Bool {
        get { UserDefaults.standard.object(forKey: "colorFix") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "colorFix") }
    }
    /// Save each new picture as soon as it has come from the camera.
    static var autoSave: Bool {
        get { UserDefaults.standard.object(forKey: "autoSave") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoSave") }
    }
    /// The look photos are shown and saved with.
    static var look: Look {
        get { (UserDefaults.standard.object(forKey: "photoLook") as? Int).flatMap { Look(rawValue: Int32($0)) } ?? .natural }
        set { UserDefaults.standard.set(Int(newValue.rawValue), forKey: "photoLook") }
    }
    /// Webcam only; photos use `look`.
    static var colorFixAmount: Float { colorFix ? 0.7 : 0.0 }
}
