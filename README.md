# PolarFlow2iOS27

Aplikacja na iOS 27 przesyłająca dane **tętna, odstępy RR i HRV** z konta **Polar Flow** (API Polar AccessLink v3) do aplikacji **Zdrowie** (HealthKit).

## Co robi

| Dane Polar | Endpoint AccessLink | Zapis w Zdrowiu |
|---|---|---|
| Tętno całodobowe 24/7 (średnie ~5 min) | `GET /v3/users/continuous-heart-rate/{date}` | jedna seria `HKQuantityType(.heartRate)` na dzień |
| Tętno z treningów (ostatnie 30 dni) | `GET /v3/exercises?samples=true` (sample-type `0`) | jedna seria na trening, `HeartRateMotionContext = active` |
| Odstępy RR z treningów | jw., próbka RR (`recording-rate: null`, kod `11`) | `HKHeartbeatSeriesSample` w 5-minutowych oknach |
| HRV z RR treningów | obliczane w aplikacji | `heartRateVariabilitySDNN`, SDNN z 5-min okien NN |
| Nocne HRV – opcja, domyślnie wyłączona | `GET /v3/users/nightly-recharge` (28 dni, `hrv_samples`) | `heartRateVariabilitySDNN`, wartość **RMSSD** oznaczona w metadanych |

- **Bez duplikatów** – każda seria ma `HKMetadataKeySyncIdentifier` (np. `polarflow.continuous-hr.<user>.<data>`) i rosnący `HKMetadataKeySyncVersion`, więc ponowna synchronizacja dnia zastępuje wcześniejszą serię.
- Pomija wartości `0`/`NULL` (brak kontaktu czujnika) i spoza zakresu 25–250 bpm.
- Brak zgody na jeden typ danych (np. RR) nie blokuje zapisu pozostałych – są pomijane z ostrzeżeniem.
- Poprawnie przelicza czas lokalny (strefa z `start_time_utc_offset` dla treningów, strefa urządzenia dla tętna 24/7, także w dni zmiany czasu).
- Synchronizacja ręczna (przycisk / przeciągnięcie listy) oraz w tle (`BGAppRefreshTask`, ok. co kilka godzin – termin wybiera system).
- Token Polar w pęku kluczy; możliwość odłączenia konta i usunięcia ze Zdrowia wszystkich danych zaimportowanych przez aplikację.

## Struktura

```
PolarFlowCore/        Swift Package – logika niezależna od UI (testowalna również na Linuksie)
  PolarModels.swift          modele JSON AccessLink
  PolarAPI.swift             OAuth2 + klient REST
  HeartRateConversion.swift  konwersja próbek Polar -> punkty tętna z datami
  HRVConversion.swift        RR -> serie uderzeń, SDNN/RMSSD, Nightly Recharge
  SyncEngine.swift           przyrostowa synchronizacja, stan, deduplikacja
App/Sources/          aplikacja SwiftUI (HealthKit, Keychain, ASWebAuthenticationSession, BGTask)
App/Resources/        Info.plist, entitlements (HealthKit)
Config/               xcconfig z danymi klienta Polar
project.yml           definicja projektu dla XcodeGen
```

## Kompilacja, instalacja na iPhonie i uruchomienie

### 0. Czego potrzebujesz

| | Wymaganie |
|---|---|
| Komputer | Mac z macOS obsługującym Xcode z SDK iOS 27 (Xcode 27 lub nowszy) |
| Telefon | iPhone z iOS 27 i kabel USB (później można instalować przez Wi-Fi) |
| Konto Apple | Apple ID. Wystarczy darmowe („Personal Team”), ale aplikacja wygaśnie po 7 dniach – szczegóły w kroku 9 |
| Konto Polar | Konto Polar Flow, na które zegarek/czujnik synchronizuje dane |
| Miejsce | ok. 40 GB wolnego miejsca na Xcode i symulatory |

Aplikacji nie da się zbudować na Windowsie ani Linuksie. Bez Maca można uruchomić tylko testy logiki (krok 10).

### 1. Zainstaluj Xcode i narzędzia

1. Zainstaluj **Xcode** z App Store (lub z <https://developer.apple.com/download/applications/>) i uruchom go raz. Zaakceptuj licencję i pozwól doinstalować komponenty. W oknie wyboru platform zaznacz **iOS**.
2. W Terminalu ustaw aktywne narzędzia i sprawdź wersję:
   ```sh
   sudo xcode-select -s /Applications/Xcode.app
   xcodebuild -version          # powinno pokazać Xcode z SDK iOS 27
   xcodebuild -showsdks | grep iphoneos
   ```
3. Zainstaluj **Homebrew** (jeśli go nie masz – <https://brew.sh>), a potem **XcodeGen**, który tworzy plik projektu Xcode z `project.yml`:
   ```sh
   /bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
   brew install xcodegen git
   ```

### 2. Pobierz kod

```sh
git clone https://github.com/marcinschmidt/PolarFlow2iOS27.git
cd PolarFlow2iOS27
git checkout claude/zealous-dirac-esmluj   # dopóki zmiany nie trafią do gałęzi głównej
```

Jeśli repozytorium jest prywatne, `git clone` poprosi o logowanie. Najprościej zalogować się przez `brew install gh && gh auth login` albo sklonować repozytorium w GitHub Desktop. Możesz też pobrać ZIP ze strony repozytorium (przycisk **Code › Download ZIP**, po wybraniu właściwej gałęzi).

### 3. Zarejestruj aplikację w Polar AccessLink

1. Wejdź na <https://admin.polaraccesslink.com> i zaloguj się kontem Polar Flow.
2. Utwórz nowego klienta (*Create client*). Podaj nazwę aplikacji, dane kontaktowe i zaakceptuj warunki.
3. W polu **Authorization callback domain / Redirect URL** wpisz dokładnie:
   ```
   polarflow2health://oauth-callback
   ```
4. Zapisz **Client ID** i **Client Secret**. Sekret pokazywany jest zwykle tylko raz; jeśli go zgubisz, wygeneruj nowy.

### 4. Uzupełnij konfigurację

```sh
cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig
open -e Config/Secrets.xcconfig
```

Uzupełnij cztery wartości:

| Klucz | Co wpisać |
|---|---|
| `POLAR_CLIENT_ID` | Client ID z kroku 3 |
| `POLAR_CLIENT_SECRET` | Client Secret z kroku 3 |
| `APP_BUNDLE_ID` | własny, unikalny identyfikator, np. `pl.kowalski.polarflow2health` (tylko litery, cyfry, kropki i myślniki) |
| `DEVELOPMENT_TEAM` | Team ID – na razie zostaw przykład, uzupełnisz w kroku 6 |

Wartości wpisuj bez cudzysłowów. Plik `Secrets.xcconfig` jest w `.gitignore`, więc klucze nie trafią do repozytorium.

### 5. Wygeneruj projekt i otwórz go w Xcode

```sh
xcodegen generate
open PolarFlow2Health.xcodeproj
```

Przy pierwszym otwarciu Xcode pobiera lokalny pakiet `PolarFlowCore` – poczekaj, aż zniknie pasek postępu na górze okna. Po każdej zmianie w `project.yml` lub dodaniu pliku uruchom `xcodegen generate` ponownie (projekt jest nadpisywany, dlatego ustawienia trzymamy w plikach `.xcconfig`, a nie w Xcode).

### 6. Podpisywanie (Signing)

1. Xcode › **Settings…** (⌘,) › **Accounts** › **+** › **Apple ID** – zaloguj się.
2. Ustal swój **Team ID** (10 znaków):
   - konto płatne: <https://developer.apple.com/account> › *Membership details* › *Team ID*;
   - konto darmowe: w nawigatorze projektu kliknij **PolarFlow2Health** › target **PolarFlow2Health** › **Signing & Capabilities** › wybierz zespół z listy *Team* („Twoje Imię (Personal Team)”). Potem w zakładce **Build Settings** wyszukaj `DEVELOPMENT_TEAM` – widoczna tam wartość to Twój Team ID.
3. Wpisz Team ID do `DEVELOPMENT_TEAM` w `Config/Secrets.xcconfig` i ponownie uruchom `xcodegen generate`. Dzięki temu zespół nie zniknie przy kolejnych regeneracjach.
4. W **Signing & Capabilities** sprawdź, że:
   - zaznaczone jest **Automatically manage signing**,
   - *Bundle Identifier* to Twój `APP_BUNDLE_ID`,
   - na liście są funkcje **HealthKit** i **Background Modes › Background fetch**,
   - nie ma czerwonych błędów. Najczęstszy błąd, *„Failed to register bundle identifier”*, oznacza zajęty identyfikator – zmień `APP_BUNDLE_ID` i wygeneruj projekt ponownie.

### 7. Przygotuj iPhone'a

1. Podłącz iPhone'a kablem do Maca, odblokuj go i na pytanie **„Zaufać temu komputerowi?”** wybierz **Zaufaj** i podaj kod.
2. W Xcode: **Window › Devices and Simulators** – telefon powinien się pojawić. Przy pierwszym podłączeniu Xcode przygotowuje symbole urządzenia; może to potrwać kilka minut.
3. Włącz **Tryb dewelopera** na iPhonie: **Ustawienia › Prywatność i ochrona › Tryb dewelopera** › włącz › **Uruchom ponownie**. Po restarcie potwierdź **Włącz** i podaj kod. (Opcja pojawia się dopiero po podłączeniu telefonu do Xcode.)
4. Opcjonalnie, żeby później instalować bez kabla: w *Devices and Simulators* zaznacz **Connect via network**.

### 8. Zbuduj i zainstaluj

1. Na górnym pasku Xcode wybierz schemat **PolarFlow2Health**, a jako cel swojego iPhone'a (nie symulator).
2. Naciśnij **▶ Run** (⌘R). Xcode skompiluje aplikację, zainstaluje ją na telefonie i uruchomi.
3. Przy pierwszej instalacji z darmowego konta iOS zablokuje uruchomienie komunikatem *„Niezaufany deweloper”*. Na iPhonie wejdź w **Ustawienia › Ogólne › VPN i urządzenia zarządzane** › sekcja *Aplikacja dewelopera* › Twój Apple ID › **Zaufaj** i uruchom aplikację ponownie z Xcode lub z ekranu początkowego.

Najpierw możesz też wypróbować aplikację na **symulatorze iPhone'a** (wybierz go jako cel i ⌘R). HealthKit i logowanie Polar działają w symulatorze, ale synchronizacja w tle jest tam zawodna.

### 9. Pierwsze uruchomienie

1. **Polar Flow › Połącz** – otworzy się okno logowania Polar. Zaloguj się i zaakceptuj udostępnianie danych. Jeśli Polar poprosi o zaakceptowanie zgód w serwisie Flow, zrób to i połącz ponownie.
2. **Zdrowie › Zezwól** – w arkuszu Zdrowia włącz **wszystkie** kategorie (Tętno, Zmienność rytmu serca, Serie uderzeń serca). Można to zmienić później w **Ustawienia › Zdrowie › Dostęp do danych i urządzenia › PolarFlow2Health**.
3. Wybierz, co synchronizować (sekcje *Ustawienia* oraz *HRV i RR*), i naciśnij **Synchronizuj teraz**. Pierwsza synchronizacja może potrwać kilka minut, zwłaszcza zapis RR z długich treningów – nie zamykaj aplikacji.
4. Sprawdź dane w aplikacji **Zdrowie › Przeglądaj › Serce**: *Tętno* oraz *Zmienność rytmu serca* › **Pokaż wszystkie dane** – źródło to „PolarFlow2Health”, urządzenie „Polar”. Same serie RR mogą nie być pokazywane jako osobny wykres w aplikacji Zdrowie, ale są zapisane i dostępne dla innych aplikacji przez HealthKit oraz w eksporcie (**Zdrowie › zdjęcie profilu › Eksportuj wszystkie dane zdrowia**).
5. Synchronizacja w tle wymaga włączonej opcji **Ustawienia › Ogólne › Odświeżanie w tle** (globalnie i dla tej aplikacji). Termin wybiera iOS – zwykle kilka razy dziennie, częściej, gdy aplikacja jest regularnie używana. Telefon musi być choć raz odblokowany po restarcie.

**Ważność instalacji.** Przy **darmowym** koncie aplikacja przestaje się uruchamiać po **7 dniach**. Wystarczy wtedy podłączyć telefon i ponownie nacisnąć ⌘R – dane w Zdrowiu i połączenie z Polar zostają. Darmowe konto pozwala mieć jednocześnie najwyżej 3 takie aplikacje na urządzeniu. **Płatne** konto Apple Developer (99 USD/rok) wydłuża ważność do roku i umożliwia instalację przez TestFlight. Przed dystrybucją komukolwiek poza sobą przenieś jednak wymianę kodu OAuth na serwer (patrz *Ważne uwagi*).

### 10. Testy

- W Xcode: **Product › Test** (⌘U) uruchamia testy pakietu `PolarFlowCore`.
- Bez Xcode (macOS lub Linux ze Swift 6): `cd PolarFlowCore && swift test` – 28 testów: parsowanie, strefy czasowe/DST, OAuth, błędy HTTP, RR/SDNN/RMSSD, silnik synchronizacji.
- **Ręczne wywołanie synchronizacji w tle:** uruchom aplikację z Xcode na telefonie, przejdź do ekranu początkowego, w Xcode naciśnij **Pause** (⌃⌘Y) i w konsoli (lldb) wpisz:
  ```
  e -l objc -- (void)[[BGTaskScheduler sharedScheduler] _simulateLaunchForTaskWithIdentifier:@"pl.polarflow2health.refresh"]
  ```
  potem **Continue** (⌃⌘Y). Logi są widoczne w konsoli Xcode oraz w aplikacji *Konsola* na Macu (filtr: `pl.polarflow2health`).

### Rozwiązywanie problemów

| Objaw | Przyczyna i rozwiązanie |
|---|---|
| `xcodegen: command not found` | Brak XcodeGen lub Homebrew w `PATH` – `brew install xcodegen`, otwórz nowy Terminal. |
| *No such module 'PolarFlowCore'* | **File › Packages › Reset Package Caches**, potem ⇧⌘K (Clean Build Folder) i ⌘B. |
| *Failed to register bundle identifier* / *No profiles for …* | Zmień `APP_BUNDLE_ID` na unikalny, sprawdź `DEVELOPMENT_TEAM`, `xcodegen generate`. |
| *Personal development teams … do not support the HealthKit capability* | Twoje darmowe konto nie obsługuje HealthKit – potrzebne jest płatne konto Apple Developer. |
| *Developer Mode disabled* | Krok 7.3. |
| *Niezaufany deweloper* | Krok 8.3. |
| W aplikacji: „Brak konfiguracji klienta Polar AccessLink” | Brak lub puste `Config/Secrets.xcconfig`. Po poprawce: ⇧⌘K i ⌘R. |
| Polar po zalogowaniu zgłasza błąd `redirect_uri` / `invalid_client` | Adres przekierowania w panelu AccessLink musi być dokładnie `polarflow2health://oauth-callback`; sprawdź Client ID i Secret. |
| „Zaakceptuj wymagane zgody w serwisie Polar Flow” (HTTP 403) | Zaloguj się na <https://flow.polar.com>, zaakceptuj zgody i połącz ponownie. |
| Synchronizacja kończy się „Brak nowych danych” | Zegarek musi najpierw zsynchronizować się z aplikacją Polar Flow. Tętno 24/7 musi być włączone na zegarku. Treningi są widoczne tylko, jeśli przesłano je **po** połączeniu konta i nie dawniej niż 30 dni temu. |
| Brak RR | Trening musiał być nagrany z czujnikiem zapisującym RR (np. H10) i z włączonym zapisem RR. |
| „Przekroczono limit zapytań” | Odczekaj 15 minut (limit krótkoterminowy) lub do następnego dnia. |
| Aplikacja przestała się uruchamiać po tygodniu | Wygasł profil darmowego konta – ponownie ⌘R z podłączonym telefonem. |

## Ważne uwagi

- **Client Secret w aplikacji.** AccessLink wymaga sekretu przy wymianie kodu na token (`POST https://polarremote.com/v2/oauth2/token`, Basic auth). Wbudowanie go w aplikację jest akceptowalne do użytku własnego/badawczego, ale przy dystrybucji (TestFlight/App Store) wymianę kodu należy przenieść na własny serwer – w kodzie to jedna metoda `PolarAPIClient.exchangeCode`.
- **Okno danych.** AccessLink zwraca tylko treningi przesłane do Flow w ciągu ostatnich 30 dni i tylko po rejestracji użytkownika u danego klienta – historii sprzed połączenia konta nie da się pobrać tym API. Pierwsza synchronizacja tętna 24/7 sięga domyślnie 7 dni wstecz (ustawialne do 28).
- **Natywna integracja Polar Flow.** Aplikacja Polar Flow sama potrafi zapisywać *treningi* w Zdrowiu. Jeśli masz ją włączoną, rozważ wyłączenie opcji „Tętno z treningów” tutaj, aby uniknąć podwójnych próbek tętna z treningów.
- **Dokładność.** Tętno 24/7 z Polar to średnie 5-minutowe, a nie pojedyncze uderzenia; w Zdrowiu oznaczone jest jako pochodzące z urządzenia „Polar” (producent Polar Electro).

## HRV i RR – metodyka

- **Skąd RR.** AccessLink udostępnia RR tylko w próbkach treningów i tylko gdy czujnik je rejestrował (np. pas Polar H10). Dokumentacja nie podaje kodu typu RR w tabeli; jedyną udokumentowaną cechą jest `recording-rate: null` („currently only with RR-data”), więc aplikacja rozpoznaje RR po tym polu oraz po kodzie `11`. Nocnych RR API nie udostępnia.
- **Oś czasu.** Czas każdego uderzenia = start treningu + suma kolejnych RR. Wartość `null` oznacza utratę sygnału o nieznanej długości, więc uderzenia po niej są pomijane (aplikacja zgłasza ich liczbę w ostrzeżeniu), żeby nie zapisywać ich w błędnym czasie.
- **Seria uderzeń.** Zapisywane są RR w zakresie 250–2000 ms; uderzenie po odrzuconym artefakcie dostaje `precededByGap = true`, więc Zdrowie nie liczy fałszywego odstępu.
- **SDNN.** W 5-minutowych oknach z odstępów NN: zakres 250–2000 ms i zmiana ≤ 20% względem poprzedniego odstępu. Okno jest pomijane, gdy NN pokrywają < 80% jego długości. Estymator z n−1. W metadanych zapisane są też liczba NN i RMSSD z tego okna. SDNN z wysiłku jest znacznie niższe niż spoczynkowe i zaniży trend HRV w Zdrowiu – wyłącz tę opcję, jeśli korzystasz z trendu z Apple Watch.
- **Nocne RMSSD.** Według specyfikacji AccessLink `heart_rate_variability_avg` i `hrv_samples` to RMSSD (ms, średnie 5-minutowe z ok. 4 h snu). HealthKit nie ma typu RMSSD, więc wartości trafiają do typu HRV SDNN z metadanymi `PolarFlow2HealthHRVMetric = RMSSD` i `PolarFlow2HealthHRVContext = sleep`. Do analiz filtruj po tych kluczach; RMSSD i SDNN nie są zamienne. Klucze `HH:mm` nie mają daty: godziny ≥ 12:00 przypisywane są do wieczoru dnia poprzedzającego `date`, a etykieta traktowana jest jako początek 5-minutowego okna (dokumentacja tego nie precyzuje).
- **Limity API.** 15 min: 500 + 20 × liczba użytkowników; 24 h: 5000 + 100 × liczba użytkowników. Przy HTTP 429 synchronizacja jest przerywana i ponawiana przy następnym uruchomieniu.
- Kod nie korzysta z API specyficznych tylko dla iOS 27 – używa stabilnych interfejsów HealthKit/SwiftUI (min. iOS 17.4 w praktyce), a cel wdrożenia ustawiony jest na 27.0. Aplikacja iOS nie była kompilowana w tym repozytorium (brak Xcode w środowisku CI); testowany jest pakiet `PolarFlowCore`.
