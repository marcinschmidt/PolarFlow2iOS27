# PolarFlow2iOS27

Aplikacja na iOS 27 przesyłająca dane **tętna** z konta **Polar Flow** (API Polar AccessLink v3) do aplikacji **Zdrowie** (HealthKit).

## Co robi

| Dane Polar | Endpoint AccessLink | Zapis w Zdrowiu |
|---|---|---|
| Tętno całodobowe 24/7 (średnie ~5 min) | `GET /v3/users/continuous-heart-rate/{date}` | jedna seria `HKQuantityType(.heartRate)` na dzień |
| Tętno z treningów (ostatnie 30 dni) | `GET /v3/exercises?samples=true` (sample-type `0`) | jedna seria na trening, `HeartRateMotionContext = active` |

- **Bez duplikatów** – każda seria ma `HKMetadataKeySyncIdentifier` (np. `polarflow.continuous-hr.<user>.<data>`) i rosnący `HKMetadataKeySyncVersion`, więc ponowna synchronizacja dnia zastępuje wcześniejszą serię.
- Pomija wartości `0`/`NULL` (brak kontaktu czujnika) i spoza zakresu 25–250 bpm.
- Poprawnie przelicza czas lokalny (strefa z `start_time_utc_offset` dla treningów, strefa urządzenia dla tętna 24/7, także w dni zmiany czasu).
- Synchronizacja ręczna (przycisk / przeciągnięcie listy) oraz w tle (`BGAppRefreshTask`, ok. co kilka godzin – termin wybiera system).
- Token Polar w pęku kluczy; możliwość odłączenia konta i usunięcia ze Zdrowia wszystkich danych zaimportowanych przez aplikację.

## Struktura

```
PolarFlowCore/        Swift Package – logika niezależna od UI (testowalna również na Linuksie)
  PolarModels.swift          modele JSON AccessLink
  PolarAPI.swift             OAuth2 + klient REST
  HeartRateConversion.swift  konwersja próbek Polar -> punkty tętna z datami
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

Testy logiki: `cd PolarFlowCore && swift test` (19 testów: parsowanie, strefy czasowe/DST, OAuth, błędy HTTP, silnik synchronizacji).

## Ważne uwagi

- **Client Secret w aplikacji.** AccessLink wymaga sekretu przy wymianie kodu na token (`POST https://polarremote.com/v2/oauth2/token`, Basic auth). Wbudowanie go w aplikację jest akceptowalne do użytku własnego/badawczego, ale przy dystrybucji (TestFlight/App Store) wymianę kodu należy przenieść na własny serwer – w kodzie to jedna metoda `PolarAPIClient.exchangeCode`.
- **Okno danych.** AccessLink zwraca tylko treningi przesłane do Flow w ciągu ostatnich 30 dni i tylko po rejestracji użytkownika u danego klienta – historii sprzed połączenia konta nie da się pobrać tym API. Pierwsza synchronizacja tętna 24/7 sięga domyślnie 7 dni wstecz (ustawialne do 28).
- **Natywna integracja Polar Flow.** Aplikacja Polar Flow sama potrafi zapisywać *treningi* w Zdrowiu. Jeśli masz ją włączoną, rozważ wyłączenie opcji „Tętno z treningów” tutaj, aby uniknąć podwójnych próbek tętna z treningów.
- **Dokładność.** Tętno 24/7 z Polar to średnie 5-minutowe, a nie pojedyncze uderzenia; w Zdrowiu oznaczone jest jako pochodzące z urządzenia „Polar” (producent Polar Electro). Danych RR/HRV aplikacja nie przenosi.
- **Limity API.** 15 min: 500 + 20 × liczba użytkowników; 24 h: 5000 + 100 × liczba użytkowników. Przy HTTP 429 synchronizacja jest przerywana i ponawiana przy następnym uruchomieniu.
- Kod nie korzysta z API specyficznych tylko dla iOS 27 – używa stabilnych interfejsów HealthKit/SwiftUI (min. iOS 17.4 w praktyce), a cel wdrożenia ustawiony jest na 27.0. Aplikacja iOS nie była kompilowana w tym repozytorium (brak Xcode w środowisku CI); testowany jest pakiet `PolarFlowCore`.
