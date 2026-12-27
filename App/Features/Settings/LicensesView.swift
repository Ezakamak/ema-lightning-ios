// SPDX-License-Identifier: Apache-2.0
import SwiftUI

@MainActor
struct LicensesView: View {
    var body: some View {
        List {
            Section {
                Text("Canberk Aslan — orijinal EMA Lightning modeli")
                Text("Özcan Çelik — EMA ONNX uyarlaması")
                Text("Erdem Tuna ve katkıda bulunanlar — Türkçe normalizer")
            } header: { SectionTitle("Katkı ve teşekkür") }
            Section {
                NavigationLink("Apache-2.0") { LicenseTextView(title: "Apache-2.0", name: "LICENSE", ext: "txt", directory: nil) }
                NavigationLink("Telif bildirimleri") { LicenseTextView(title: "Bildirimler", name: "NOTICE", ext: "txt", directory: nil) }
            } header: { SectionTitle("Uygulama") }
            Section {
                Text("LAME / lamejs 1.2.1 · LGPL-3.0. Bu bileşen kendi lisansıyla dağıtılır ve değiştirilebilir. Uygulamanın kaynak kodu Apache-2.0 lisanslıdır.").font(.footnote)
                NavigationLink("LGPL-3.0") { LicenseTextView(title: "LGPL-3.0", name: "COPYING", ext: "LESSER", directory: "MP3") }
                NavigationLink("GPL-3.0 lisans metni") { LicenseTextView(title: "GPL-3.0", name: "COPYING", ext: "", directory: "MP3") }
                if let url = Bundle.main.url(forResource: "lamejs-1.2.1-source", withExtension: "tgz", subdirectory: "MP3") {
                    ShareLink("Kodlayıcının kaynak arşivi", item: url)
                }
                Link("LAME projesi", destination: URL(string: "https://lame.sourceforge.io")!)
            } header: { SectionTitle("MP3 kodlayıcı") }
            Section {
                Text("Enpe AI TTS (Turbo6): Apache-2.0; Vocos vokoderi: MIT; Türkçe normalleştirme listeleri: Apache-2.0. Eğitim verisi atıfları (CC BY 4.0) model kartındadır. Antalia-2 Mini (PatientDesk AI): Apache-2.0; metin ön yüzü verisi kısmen CMU Telaffuz Sözlüğü’nden türetilmiştir. Yazgı-TTS-1 (Erkam Kavak): Apache-2.0, ONNX/INT8 biçimine dönüştürülmüş; eğitim verisi atıfları (CC BY 4.0, CC BY 3.0) model kartındadır. Lisans metinleri Sesler sayfasındadır.").font(.footnote)
            } header: { SectionTitle("İsteğe bağlı sesler (indirilirse)") }
            Section {
                Text("EMA modeli ve Türkçe normalizer: Apache-2.0. ONNX Runtime: MIT. Tam lisanslar, bildirimler ve kaynak sürümleri uygulama paketinde ve GitHub’daki bağımlılık dökümünde korunur.").font(.footnote)
                Link("Bağımlılık lisans dökümü", destination: URL(string: "https://github.com/Ezakamak/ema-lightning-ios/blob/main/docs/DEPENDENCIES.md")!)
            } header: { SectionTitle("Diğer bileşenler") }
        }.pageList().dockInset().navigationTitle("Lisanslar").navigationBarTitleDisplayMode(.inline)
    }
}
@MainActor
struct LicenseTextView: View {
    let title: String
    let name: String
    let ext: String
    let directory: String?
    var body: some View {
        ScrollView {
            Text(contents).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).padding(Metrics.margin)
        }.navigationTitle(title).navigationBarTitleDisplayMode(.inline)
    }
    private var contents: String {
        guard let url = Bundle.main.url(forResource: name, withExtension: ext.isEmpty ? nil : ext, subdirectory: directory),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "Lisans metni okunamadı." }
        return text
    }
}
