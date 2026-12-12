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

## Uruchomienie

1. **Zarejestruj klienta** na <https://admin.polaraccesslink.com>:
   - Redirect URL: `polarflow2health://oauth-callback`
   - zapisz *Client ID* i *Client Secret*.
2. `cp Config/Secrets.example.xcconfig Config/Secrets.xcconfig` i wpisz oba klucze.
3. Wygeneruj projekt (macOS, Xcode z SDK iOS 27):
   ```sh
   brew install xcodegen
   xcodegen generate
   open PolarFlow2Health.xcodeproj
   ```
4. W *Signing & Capabilities* wybierz swój zespół (HealthKit wymaga podpisanej aplikacji; działa także darmowe konto deweloperskie). W razie potrzeby zmień `PRODUCT_BUNDLE_IDENTIFIER` w `project.yml`.
5. Uruchom na iPhonie → **Połącz** (logowanie Polar Flow) → **Zezwól** (Zdrowie) → **Synchronizuj teraz**.

Testy logiki: `cd PolarFlowCore && swift test` (28 testów: parsowanie, strefy czasowe/DST, OAuth, błędy HTTP, RR/SDNN/RMSSD, silnik synchronizacji).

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
