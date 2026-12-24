import Foundation
import Testing
@testable import ParolaCore

@Suite("A file's own name")
struct OwnersFileNameTests {
    @Test("names somebody gave", arguments: [
        "Lecture 7 - Hot cities.m4a", "Call with Anna.m4a", "Interview.mp3", "CS4820.mp4", "Lecture7.wav", "2026-12-24 Budget.m4a",
        "Interview Anna [dQw4w9WgXcQ].m4a", "Zoom call with Marco.mp4", "S02E03.mp4", "Dr. Rossi", "Jan.m4a", "Recording for Lena.m4a", "Meeting 3.m4a",
        "Lezione 7 - Città calde.m4a", "Riunione di condominio 24.12.2026.m4a", "Nota per Domenica.m4a", "Domenica.m4a", "Registrazione tesi.m4a",
        "Vorlesung 3.m4a", "Aufnahme Oma.m4a", "Gespräch mit Jürgen am 3. März.m4a", "Clase de historia.m4a", "Reunión 12 enero vecinos.m4a",
        "Cours de droit.m4a", "Réunion du 24 décembre.m4a", "Enregistrement grand-mère.m4a", "会議 12.m4a", "Интервью.mp3", "録.m4a",
    ])
    func owners(_ name: String) {
        #expect(OwnersFileName.isOwners(name), "\(name)")
    }

    @Test("names a recorder, a phone or a chat app made up", arguments: [
        "REC_0001.wav", "Recording 12.m4a", "New Recording 3.m4a", "NewRecording12.m4a", "audio.m4a", "Zoom0004.WAV", "ZOOM0004_LR.WAV",
        "WhatsApp Audio 2026-12-24 at 10.12.31.opus", "PTT-20261224-WA0003.opus", "AUD-20261224-WA0001.m4a", "GMT20261224-101500_Recording.m4a",
        "2026-12-24.m4a", "24.12.2026", "20261224_101231.m4a", "0001.wav", "24 Dec 2026 at 10.12.m4a", "Voice 001.m4a", "DM650012.WMA", "DS_30001.DS2",
        "IMG_4021.MOV", "VID_20261224_101231.mp4", "GX010012.MP4", "Screen Recording 2026-12-24 at 10.12.31.mov", "Track 01.mp3", "untitled.wav",
        "3F2504E0-4F89-11D3-9A0C-0305E82C3301.m4a", "dQw4w9WgXcQ.m4a", "3f2a9c1be07d.mp3", "parola-dictation-3F2504E0-4F89-11D3-9A0C-0305E82C3301.wav",
        "Nuova registrazione 4.m4a", "Memo vocale.m4a", "Registrazione schermo 2026-12-24 alle 10.12.31.mov", "Messaggio vocale 24 dicembre 2026.ogg",
        "Neue Aufnahme 7.m4a", "Sprachmemo 12.m4a", "Bildschirmaufnahme 2026-12-24 um 10.12.31.mov", "Aufnahme vom 3. März 2026 um 9 Uhr.m4a",
        "Nueva grabación 2.m4a", "Nota de voz 24 dic 2026.m4a", "Grabación de pantalla 2026-12-24 a las 10.12.31.mov",
        "Nouvel enregistrement 5.m4a", "Mémo vocal.m4a", "Enregistrement de l’écran 2026-12-24 à 10.12.31.mov", "Message vocal du 24 décembre 2026.m4a",
    ])
    func madeUp(_ name: String) {
        #expect(!OwnersFileName.isOwners(name), "\(name)")
    }
}
