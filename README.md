# Argento — fotocamera manuale per iPhone

App fotocamera ispirata a Halide:

- **RAW "Zero"**: un solo scatto Bayer RAW, sviluppato senza AI, senza HDR e senza tone mapping locale. Salva JPG + DNG abbinati nel Rullino.
- **8 Look** applicati già nel mirino: Zero, Terra (Velvia), Ritratto (Portra 400), Pesca (Portra 800), Zefiro (Reala), Diapo (Kodachrome), Noir (Tri-X) e Base. Ognuno unisce una simulazione di pellicola misurata (LUT 3D) a un motore pellicola: grana, halation, vignettatura e micro contrasto.
- **Controlli manuali**: ISO, tempo di scatto, compensazione EV (anche con uno swipe verticale sul mirino), messa a fuoco manuale, bilanciamento del bianco in Kelvin.
- **Strumenti**: focus peaking, istogramma live, griglie (terzi e sezione aurea), formati 4:3, 3:2, 1:1 e 16:9, scelta delle lenti (0.5×, 1×, tele).
- **Photo Lab**: tocchi la miniatura e risviluppi l'ultimo RAW con un altro Look, un'altra esposizione o un'altra pellicola.
- **Modalità Apple**: l'elaborazione normale dell'iPhone, per il buio e le scene in movimento.

Richiede iOS 17 o successivo.

---

## 1. Compilare l'app con GitHub (gratis, senza Mac)

1. Crea un account su <https://github.com> e poi un nuovo repository: **+ → New repository**, nome `argento`, **Public** (così i minuti di compilazione su Mac sono gratis).
2. Nel repository vuoto clicca **uploading an existing file** e trascina **tutto il contenuto** di questa cartella (`Argento/`, `project.yml`, `README.md` e la cartella `.github`). Poi **Commit changes**.
   - Se la cartella `.github` non viene caricata (succede con alcuni browser), creala a mano: **Add file → Create new file**, scrivi come nome `.github/workflows/build.yml` e incolla dentro il contenuto del file `build.yml`.
3. Apri la scheda **Actions**. Parte da sola la build "Build Argento" (in alternativa: **Run workflow**). Dura 5–10 minuti.
4. Quando c'è la spunta verde, apri la build e in fondo, sotto **Artifacts**, scarica **Argento-ipa**. È uno zip: dentro c'è `Argento.ipa`.

**Se la build fallisce (croce rossa):** apri il passaggio "Compila (senza firma)", cerca le righe che contengono `error:` e incollale in chat. Correggo il codice e ti mando i file aggiornati.

## 2. Installarla sull'iPhone (da Windows)

1. Installa **iTunes** e **iCloud** dal sito Apple, non dal Microsoft Store.
2. Installa **Sideloadly** (<https://sideloadly.io>).
3. Collega l'iPhone con il cavo e premi "Autorizza" sul telefono.
4. In Sideloadly trascina `Argento.ipa`, inserisci il tuo Apple ID e premi **Start**.
5. Sull'iPhone:
   - Impostazioni → Privacy e sicurezza → **Modalità sviluppatore** → attiva e riavvia;
   - Impostazioni → Generali → **VPN e gestione dispositivi** → tocca il tuo Apple ID → **Autorizza**.

Con l'Apple ID gratuito l'app va rifirmata ogni 7 giorni. Per non doverlo fare a mano, configura **SideStore** (<https://sidestore.io>): fa i rinnovi direttamente dall'iPhone. Le foto già scattate restano comunque nel Rullino anche se l'app scade.

## 3. Come si usa

| Gesto o tasto | Cosa fa |
|---|---|
| Tocco sul mirino | Mette a fuoco ed espone in quel punto |
| Swipe su/giù sul mirino | Compensazione dell'esposizione (EV) in modalità AUTO |
| ISO / S / EV in alto | Aprono il cursore corrispondente; ISO e S passano in manuale |
| AUTO/MAN | Passa da esposizione automatica a manuale |
| AF/MF | Messa a fuoco manuale (sinistra = vicino, destra = infinito) |
| PEAK | Focus peaking: i bordi a fuoco diventano rossi |
| WB | Bilanciamento del bianco in Kelvin |
| RAW/APPLE | Sviluppo Argento oppure elaborazione Apple |
| Tasto Look (in basso a destra) | Scegli il Look |
| Miniatura (in basso a sinistra) | Photo Lab sull'ultimo scatto |

**Consiglio:** come con Process Zero, il RAW rende al meglio con buona luce. Al buio usa la modalità APPLE.

## Crediti

Le simulazioni di pellicola (cartella `Argento/LUTs`) derivano dalla **RawTherapee Film Simulation Collection** di Pat David e altri, distribuita con licenza [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). Sono state ricampionate a 33 punti per lato. I nomi delle pellicole indicano solo a cosa si ispirano: non c'è nessun legame con Kodak o Fujifilm.

## Struttura del codice

- `CameraController.swift`: sessione della fotocamera, controlli manuali, scatto RAW e istogramma.
- `FilmEngine.swift`: LUT dei Look, grana, halation, vignettatura e focus peaking.
- `Developer.swift`: sviluppo del RAW e salvataggio JPG + DNG.
- `Models.swift`: definizione dei Look (per modificarli basta cambiare i numeri), formati e griglie.
- `CameraView.swift` e `EditorView.swift`: interfaccia.
