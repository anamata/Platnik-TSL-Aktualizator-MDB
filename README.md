# Płatnik TSL Aktualizator

Program zmienia adres listy zaufania (TSL) u **wszystkich** płatników, którzy mają już takie ustawienie w lokalnej bazie ZUS Płatnika. Przydaje się, gdy Płatnik nie może pobrać listy ze starego adresu, w szczególności dla biur rachunkowych z wieloma płatnikami.

To nieoficjalne narzędzie, które zapisuje zmiany w bazie Płatnika. Działa na Windows 10 i 11 z lokalną bazą w pliku .mdb. Nie wymaga instalacji Microsoft Access ani połączenia z internetem.

## Jak użyć

1. Kliknij [ostatni release](https://github.com/anamata/Platnik-TSL-Aktualizator-MDB/releases/latest/download/Platnik-TSL-Aktualizator.bat) na githubie i zapisz plik BAT.
2. Zamknij Płatnika.
3. Przeciągnij plik bazy .mdb na pobrany plik BAT. Możesz też uruchomić BAT dwuklikiem i wskazać bazę. Jeśli nie wiesz, który plik wybrać, zapytaj osobę opiekującą się Płatnikiem.
4. Podaj hasło bazy. Jeśli baza nie ma hasła, naciśnij Enter. Przy pytaniu o adres ponownie naciśnij Enter, aby użyć domyślnego adresu.
5. Wybierz **A** lub naciśnij **Enter**, żeby sprawdzić bazę bez zapisu. Po analizie wrócisz do menu. Wybierz **Z**, żeby zapisać zmiany, albo **C** lub **Esc**, żeby zamknąć program. Program najpierw utworzy kopię zapasową obok bazy.
6. Po komunikacie o pomyślnej weryfikacji otwórz Płatnika i zaktualizuj w nim listy TSL. Narzędzie zmienia ich adres. Pobranie list nadal odbywa się w Płatniku.

## Co zrobić w razie błędu

Zostaw Płatnika zamkniętego. Zapisz komunikat błędu i zachowaj pliki obok bazy. Zweryfikowaną kopię poznasz po dacie i godzinie w nazwie, np. `baza.mdb.kopia-20261204-153045-1234567.mdb`. Jej nazwę program pokazuje też na ekranie.

Jeśli błąd pojawił się podczas zapisu albo Płatnik nie otwiera potem bazy, poproś osobę opiekującą się Płatnikiem o przywrócenie kopii z tego uruchomienia. Jeśli program pozostawił również plik z końcówką `.oryginal.mdb`, zachowaj go razem z kopią. Przed przywróceniem zachowaj także plik, który obecnie nosi nazwę bazy.

Koniecznie zgłoś napotkany błąd na githubie.

[Opis problemu w Płatniku](https://psz.zus.pl/web/guest/-/program-p%C5%82atnik-utrudnienia-zwi%C4%85zane-z-pobieraniem-list-ts?redirect=%2Fweb%2Fguest%2Fo-zus%2Fkomunikaty%2Fkomunikaty-techniczne) · [Licencja 0BSD](LICENSE)
