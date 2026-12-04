@echo off
setlocal DisableDelayedExpansion
rem Naglowek CMD jest w ASCII. PowerShell czyta dalsza czesc jako UTF-8.
rem Na Windows 64-bit SysWOW64 zawiera PowerShell x86 wymagany przez Jet.
rem Na Windows 32-bit uzywamy System32. Sciezki przekazujemy przez srodowisko.
set "TSL_BAT=%~f0"
set "TSL_MDB=%~1"
set "TSL_PS=%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe"
if exist "%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe" set "TSL_PS=%SystemRoot%\SysWOW64\WindowsPowerShell\v1.0\powershell.exe"
if not exist "%TSL_PS%" (
    echo Blad: nie znaleziono 32-bitowego Windows PowerShell.
    pause
    exit /b 2
)
rem Znacznik dzieli BAT na naglowek i kod PowerShell. Tylko ten kod wykonujemy.
"%TSL_PS%" -NoLogo -NoProfile -Command "$ErrorActionPreference='Stop'; $tekst=[IO.File]::ReadAllText($env:TSL_BAT,[Text.Encoding]::UTF8); $czesci=$tekst -split '(?m)^# --- POWERSHELL ---\r?$',2; exit (& ([scriptblock]::Create($czesci[1])))"
exit /b %errorlevel%
# --- POWERSHELL ---

param(
    [string]$BazaAudytu,
    [Security.SecureString]$HasloAudytu,
    [string]$AdresAudytu
)

# Konfiguracja
$domyslnyAdresTsl = 'https://ec.europa.eu/tools/lotl/eu-lotl.xml'

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
if ([Console]::IsInputRedirected) { [Console]::InputEncoding = [Text.UTF8Encoding]::new($false) }
$haslo = $null
$kopia = $null
$oryginalPoPodmianie = $null
$rozpoczetoPodmiane = $false
$zamknietoZMenu = $false
$robocza = $null
$blokadaZapisu = $null
$uzyskanoBlokade = $false
$zatwierdzono = $false
$etap = 'uruchomienie'

# Wejście i dostęp do pliku

function Wczytaj-Tekst([string]$Pytanie) {
    Write-Host "$Pytanie " -NoNewline
    $odpowiedz = [Console]::ReadLine()
    if ($null -eq $odpowiedz) { throw 'Zakończono wprowadzanie danych.' }
    return $odpowiedz
}

function Pobierz-SciezkeMdb([string]$Sciezka) {
    if ($Sciezka -notmatch '^[A-Za-z]:[\\/][^:]+$') {
        throw 'Wskaż pełną ścieżkę do lokalnego pliku MDB.'
    }
    $pelna = [IO.Path]::GetFullPath($Sciezka)
    $dysk = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($pelna))
    if ($dysk.DriveType -notin 'Fixed', 'Removable' -or
        [IO.Path]::GetExtension($pelna) -ine '.mdb' -or -not [IO.File]::Exists($pelna)) {
        throw 'Plik MDB nie istnieje, jest niedostępny lub nie znajduje się na lokalnym dysku.'
    }
    $element = [IO.FileInfo]::new($pelna)
    while ($null -ne $element) {
        if ($element.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw 'Wskaż plik MDB przez ścieżkę bez dowiązań i punktów ponownej analizy.'
        }
        if ($element -is [IO.FileInfo]) { $element = $element.Directory }
        else { $element = $element.Parent }
    }
    return $pelna
}

function Sprawdz-DostepWylaczny {
    if (Get-Process -Name 'P2', 'Platnik' -ErrorAction SilentlyContinue) {
        throw 'Zamknij program Płatnik i uruchom narzędzie ponownie.'
    }
    try {
        $plik = [IO.File]::Open($sciezka, 'Open', 'Read', 'None')
        $plik.Dispose()
    } catch {
        throw 'Nie udało się uzyskać wyłącznego dostępu. Zamknij programy używające bazy i sprawdź uprawnienia.'
    }
}

function Wczytaj-Tryb {
    Write-Host 'Tryb [A/Enter = analiza bez zapisu, ' -NoNewline
    Write-Host 'Z = aktualizacja' -ForegroundColor Cyan -NoNewline
    Write-Host ', C/Esc = zamknij]: ' -NoNewline
    if ([Console]::IsInputRedirected) {
        $odpowiedz = [Console]::ReadLine()
        if ($null -eq $odpowiedz) { return 'C' }
        return $odpowiedz.Trim()
    }

    $odpowiedz = ''
    while ($true) {
        $klawisz = [Console]::ReadKey($true)
        if ($klawisz.Key -eq 'Escape' -or ($klawisz.KeyChar -ieq 'c' -and -not $odpowiedz)) {
            Write-Host ''
            return 'C'
        }
        if ($klawisz.Key -eq 'Enter') {
            Write-Host ''
            return $odpowiedz.Trim()
        }
        if ($klawisz.Key -eq 'Backspace' -and $odpowiedz.Length -gt 0) {
            $odpowiedz = $odpowiedz.Substring(0, $odpowiedz.Length - 1)
            [Console]::Write(("{0} {0}" -f [char]8))
        } elseif (-not [char]::IsControl($klawisz.KeyChar)) {
            $odpowiedz += $klawisz.KeyChar
            [Console]::Write($klawisz.KeyChar)
        }
    }
}

function Wczytaj-HasloMdb {
    $monit = 'Podaj hasło bazy MDB (Enter, jeśli baza nie ma hasła)'
    if (-not [Console]::IsInputRedirected) {
        return (Read-Host -Prompt $monit -AsSecureString)
    }

    # Przy przekierowanym wejściu akceptujemy wyłącznie pustą linię.
    Write-Host "$($monit): " -NoNewline
    if ([Console]::ReadLine() -cne '') {
        throw 'Aby podać hasło, uruchom narzędzie w interaktywnej konsoli.'
    }
}

function Otworz-Baze([string]$Tryb, [string]$Plik = $sciezka) {
    $ustawienia = [Data.OleDb.OleDbConnectionStringBuilder]::new()
    $ustawienia.Provider = 'Microsoft.Jet.OLEDB.4.0'
    $ustawienia['Data Source'] = $Plik
    $ustawienia['Mode'] = $Tryb
    # Bez puli połączeń Jet zwalnia uchwyt podczas zamykania połączenia.
    $ustawienia['OLE DB Services'] = -4
    if ($null -ne $haslo -and $haslo.Length -gt 0) {
        $wskaznik = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($haslo)
        try {
            $ustawienia['Jet OLEDB:Database Password'] =
                [Runtime.InteropServices.Marshal]::PtrToStringBSTR($wskaznik)
        } finally {
            [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($wskaznik)
        }
    }
    $baza = [Data.OleDb.OleDbConnection]::new($ustawienia.ConnectionString)
    $ustawienia.Clear()
    try {
        $baza.Open()
        return $baza
    } catch {
        $baza.Dispose()
        # Komunikat dostawcy mógłby zawierać dane napisu połączenia.
        throw 'Jet nie otworzył bazy. Sprawdź hasło, format MDB, uprawnienia oraz dostępność 32-bitowego Jet.'
    }
}

# Schemat i analiza

function Sprawdz-Schemat($Baza) {
    $tabela = 'PARAMETRY_PRZEKAZU'
    $tabele = $Baza.GetOleDbSchemaTable(
        [Data.OleDb.OleDbSchemaGuid]::Tables, @($null, $null, $tabela, 'TABLE'))
    $klucz = $Baza.GetOleDbSchemaTable(
        [Data.OleDb.OleDbSchemaGuid]::Primary_Keys, @($null, $null, $tabela))
    $kolumny = $Baza.GetOleDbSchemaTable(
        [Data.OleDb.OleDbSchemaGuid]::Columns, @($null, $null, $tabela, $null))

    if ($tabele.Rows.Count -ne 1 -or $klucz.Rows.Count -ne 1 -or
        $klucz.Rows[0]['COLUMN_NAME'] -ne 'ID') {
        throw 'Wymagana jest lokalna tabela PARAMETRY_PRZEKAZU z kluczem głównym ID.'
    }
    $wedlugNazwy = @{}
    foreach ($kolumna in $kolumny.Rows) { $wedlugNazwy[$kolumna['COLUMN_NAME']] = $kolumna }
    if ($null -eq $wedlugNazwy['ID'] -or $wedlugNazwy['ID']['DATA_TYPE'] -ne 3) {
        throw 'Kolumna ID musi być 32-bitową liczbą całkowitą.'
    }
    foreach ($nazwa in 'NAZWA', 'WARTOSC') {
        $kolumna = $wedlugNazwy[$nazwa]
        # Jet zgłasza pola TEXT jako typ Unicode (DBTYPE_WSTR).
        if ($null -eq $kolumna -or $kolumna['DATA_TYPE'] -ne 130 -or
            $kolumna['CHARACTER_MAXIMUM_LENGTH'] -lt 1 -or
            $kolumna['CHARACTER_MAXIMUM_LENGTH'] -gt 255) {
            throw "Wymagana jest kolumna tekstowa $nazwa o długości do 255 znaków."
        }
    }
    if ($wedlugNazwy['NAZWA']['CHARACTER_MAXIMUM_LENGTH'] -lt 'TSL_URL'.Length) {
        throw 'Kolumna NAZWA jest zbyt krótka.'
    }
    $relacje = $Baza.GetOleDbSchemaTable(
        [Data.OleDb.OleDbSchemaGuid]::Foreign_Keys, @($null, $null, $tabela))
    foreach ($relacja in $relacje.Rows) {
        if ($relacja['PK_COLUMN_NAME'] -eq 'WARTOSC') {
            throw 'Kolumna WARTOSC jest używana jako klucz w relacji. Zapis mógłby zmienić inne rekordy.'
        }
    }
    return [int]$wedlugNazwy['WARTOSC']['CHARACTER_MAXIMUM_LENGTH']
}

function Odczytaj-Parametry($Baza, $Transakcja) {
    $polecenie = $Baza.CreateCommand()
    try {
        $polecenie.Transaction = $Transakcja
        $polecenie.CommandText = 'SELECT [ID], [NAZWA], [WARTOSC] FROM [PARAMETRY_PRZEKAZU] WHERE [NAZWA] = ? ORDER BY [ID]'
        $polecenie.Parameters.Add('nazwa', [Data.OleDb.OleDbType]::VarWChar, 7).Value = 'TSL_URL'
        $czytnik = $polecenie.ExecuteReader()
        try {
            while ($czytnik.Read()) {
                # Porównanie Jet ignoruje wielkość liter i może pomijać końcowe spacje.
                if ([string]::Equals($czytnik.GetString(1), 'TSL_URL', [StringComparison]::Ordinal)) {
                    $wartosc = $null
                    if (-not $czytnik.IsDBNull(2)) { $wartosc = $czytnik.GetString(2) }
                    [pscustomobject]@{ Id = $czytnik.GetInt32(0); Wartosc = $wartosc }
                }
            }
        } finally { $czytnik.Dispose() }
    } finally { $polecenie.Dispose() }
}

function Pokaz-Podglad($Rekordy, $DoZmiany) {
    $liczniki = [Collections.Generic.Dictionary[string,int]]::new([StringComparer]::Ordinal)
    foreach ($rekord in $Rekordy) {
        $etykieta = switch ($true) {
            ($null -eq $rekord.Wartosc) { '(NULL)'; break }
            ($rekord.Wartosc -eq '') { '(pusta wartość)'; break }
            default {
                $json = ConvertTo-Json -InputObject $rekord.Wartosc -Compress
                [regex]::Replace($json, '[\p{Cc}\p{Cf}]', {
                    param($znak)
                    '\u{0:x4}' -f [int][char]$znak.Value
                })
            }
        }
        if (-not $liczniki.ContainsKey($etykieta)) { $liczniki[$etykieta] = 0 }
        $liczniki[$etykieta]++
    }
    Write-Host ''
    Write-Host ('{0,8}  {1}' -f 'Liczba', 'Dotychczasowa wartość') -ForegroundColor Cyan
    Write-Host ('-' * 58)
    foreach ($etykieta in ($liczniki.Keys | Sort-Object)) {
        Write-Host ('{0,8}  {1}' -f $liczniki[$etykieta], $etykieta)
    }
    Write-Host ('-' * 58)
    Write-Host ('{0,8}  Znalezione rekordy TSL_URL' -f $Rekordy.Count)
    Write-Host ('{0,8}  Rekordy wymagające zmiany' -f $DoZmiany.Count)
}

function Pokaz-BrakiPlatnikow($Baza) {
    $guidy = [Data.OleDb.OleDbSchemaGuid]
    $tabela = $Baza.GetOleDbSchemaTable($guidy::Tables, @($null, $null, 'PLATNIK', 'TABLE'))
    $platnik = $Baza.GetOleDbSchemaTable($guidy::Columns, @($null, $null, 'PLATNIK', 'ID'))
    $parametr = $Baza.GetOleDbSchemaTable($guidy::Columns, @($null, $null, 'PARAMETRY_PRZEKAZU', 'ID_PLATNIK'))
    $klucz = $Baza.GetOleDbSchemaTable($guidy::Primary_Keys, @($null, $null, 'PLATNIK'))
    if ($tabela.Rows.Count -ne 1 -or $klucz.Rows.Count -ne 1 -or $klucz.Rows[0]['COLUMN_NAME'] -ne 'ID' -or
        $platnik.Rows.Count -ne 1 -or $parametr.Rows.Count -ne 1 -or
        $platnik.Rows[0]['DATA_TYPE'] -ne 3 -or $parametr.Rows[0]['DATA_TYPE'] -ne 3) {
        Write-Host 'Nie można policzyć braków u płatników w tym schemacie.' -ForegroundColor Yellow
        return
    }

    $zRekordem = [Collections.Generic.HashSet[int]]::new()
    $zAdresem = [Collections.Generic.HashSet[int]]::new()
    $polecenie = $Baza.CreateCommand()
    try {
        $polecenie.CommandText = 'SELECT [ID_PLATNIK], [NAZWA], [WARTOSC] FROM [PARAMETRY_PRZEKAZU] WHERE [NAZWA] = ?'
        $polecenie.Parameters.Add('nazwa', [Data.OleDb.OleDbType]::VarWChar, 7).Value = 'TSL_URL'
        $czytnik = $polecenie.ExecuteReader()
        try {
            while ($czytnik.Read()) {
                if ($czytnik.IsDBNull(0) -or -not [object]::Equals($czytnik.GetString(1), 'TSL_URL')) { continue }
                $id = $czytnik.GetInt32(0)
                $null = $zRekordem.Add($id)
                if (-not $czytnik.IsDBNull(2) -and -not [string]::IsNullOrWhiteSpace($czytnik.GetString(2))) {
                    $null = $zAdresem.Add($id)
                }
            }
        } finally { $czytnik.Dispose() }
        $polecenie.Parameters.Clear()
        $polecenie.CommandText = 'SELECT [ID] FROM [PLATNIK]'
        $brakRekordu = 0
        $brakAdresu = 0
        $czytnik = $polecenie.ExecuteReader()
        try {
            while ($czytnik.Read()) {
                $id = $czytnik.GetInt32(0)
                if (-not $zRekordem.Contains($id)) { $brakRekordu++ }
                elseif (-not $zAdresem.Contains($id)) { $brakAdresu++ }
            }
        } finally { $czytnik.Dispose() }
    } finally { $polecenie.Dispose() }
    Write-Host ('{0,8}  Płatnicy bez rekordu TSL_URL' -f $brakRekordu)
    Write-Host ('{0,8}  Płatnicy z rekordem TSL_URL, ale bez adresu' -f $brakAdresu)
}

# Kopia, transakcja i weryfikacja

function Nowy-PlikMdb([string]$Cel) {
    if (-not $obslugujeAcl) {
        return [IO.File]::Open($Cel, 'CreateNew', 'ReadWrite', 'None')
    }
    # DACL jest przekazywana już przy utworzeniu, przed zapisaniem danych.
    $plik = [IO.FileStream]::new($Cel, 'CreateNew', [Security.AccessControl.FileSystemRights]::Modify,
        'None', 4096, [IO.FileOptions]::None, $daclKopii)
    try {
        $prawa = $plik.GetAccessControl().GetSecurityDescriptorSddlForm($sekcjeAcl)
        if ($prawa -cne $wzorzecAclKopii) {
            throw 'Windows nie zachował właściciela lub uprawnień kopii MDB.'
        }
        return $plik
    } catch { $plik.Dispose(); throw }
}

function Zrob-Kopie {
    $znacznik = [DateTime]::Now.ToString('yyyyMMdd-HHmmss-fffffff', [Globalization.CultureInfo]::InvariantCulture)
    $cel = "$sciezka.kopia-$znacznik.mdb"
    $niepelna = "$cel.niepelna.tmp"
    $zrodlo = [IO.File]::Open($sciezka, 'Open', 'Read', 'None')
    try {
        $wyjscie = Nowy-PlikMdb $niepelna
        try {
            $zrodlo.CopyTo($wyjscie)
            $wyjscie.Flush($true)
            $zrodlo.Position = 0
            $wyjscie.Position = 0
            $sha = [Security.Cryptography.SHA256]::Create()
            try {
                $oryginal = [BitConverter]::ToString($sha.ComputeHash($zrodlo))
                $kopiaHash = [BitConverter]::ToString($sha.ComputeHash($wyjscie))
                if ($oryginal -cne $kopiaHash) { throw 'Niezgodna suma SHA-256 kopii.' }
            } finally { $sha.Dispose() }
        } catch {
            throw "Kopia jest niekompletna lub niezweryfikowana: $niepelna"
        } finally { $wyjscie.Dispose() }
    } finally { $zrodlo.Dispose() }
    # Tylko ukończona i zweryfikowana kopia otrzymuje nazwę do odzyskiwania.
    [IO.File]::Move($niepelna, $cel)
    return [pscustomobject]@{ Sciezka = $cel; Hash = $oryginal }
}

function Aktualizuj-Parametry($Baza, $Transakcja, $DoZmiany, [int]$Limit) {
    $polecenie = $Baza.CreateCommand()
    try {
        $polecenie.Transaction = $Transakcja
        $polecenie.CommandText = 'UPDATE [PARAMETRY_PRZEKAZU] SET [WARTOSC] = ? WHERE [ID] = ? AND [NAZWA] = ?'
        # OLE DB wiąże parametry w kolejności znaków zapytania.
        $polecenie.Parameters.Add('wartosc', [Data.OleDb.OleDbType]::VarWChar, $Limit).Value = $adres
        $parametrId = $polecenie.Parameters.Add('id', [Data.OleDb.OleDbType]::Integer)
        $polecenie.Parameters.Add('nazwa', [Data.OleDb.OleDbType]::VarWChar, 7).Value = 'TSL_URL'
        foreach ($rekord in $DoZmiany) {
            $parametrId.Value = $rekord.Id
            if ($polecenie.ExecuteNonQuery() -ne 1) {
                throw 'Aktualizacja rekordu zwróciła nieoczekiwaną liczbę zmienionych wierszy.'
            }
        }
    } finally { $polecenie.Dispose() }
}

function Sprawdz-Wynik($Przed, $Po) {
    if ($Przed.Count -ne $Po.Count) { throw 'Liczba rekordów TSL_URL zmieniła się.' }
    for ($i = 0; $i -lt $Przed.Count; $i++) {
        if ($Przed[$i].Id -ne $Po[$i].Id -or -not [object]::Equals($Po[$i].Wartosc, $adres)) {
            throw 'Identyfikator lub adres rekordu TSL_URL jest niezgodny z oczekiwanym wynikiem.'
        }
    }
}

try {
    Write-Host ''
    Write-Host 'Płatnik  |  Aktualizator TSL' -ForegroundColor Cyan
    Write-Host ('-' * 58)
    Write-Host 'Przed rozpoczęciem zamknij program Płatnik.'

    if ([Environment]::Is64BitProcess) { throw 'Jet wymaga 32-bitowego Windows PowerShell.' }
    $etap = 'wybór bazy'
    $wejscie = $env:TSL_MDB
    if ($BazaAudytu) { $wejscie = $BazaAudytu }
    if (-not $wejscie) { $wejscie = (Wczytaj-Tekst 'Podaj pełną ścieżkę z nazwą pliku MDB lub przeciągnij plik do tego okna:').Trim().Trim('"') }
    $sciezka = Pobierz-SciezkeMdb $wejscie
    Write-Host "Baza: $sciezka"
    Sprawdz-DostepWylaczny
    if ($BazaAudytu) {
        $haslo = $HasloAudytu
    } else {
        $haslo = Wczytaj-HasloMdb
    }
    $etap = 'wybór adresu i trybu'
    if ($BazaAudytu) { $adres = $AdresAudytu }
    else {
        Write-Host "Domyślny adres: $domyslnyAdresTsl"
        $adres = (Wczytaj-Tekst 'Nowy adres HTTPS [Enter = domyślny]:').Trim()
    }
    if (-not $adres) { $adres = $domyslnyAdresTsl }
    $uri = $null
    if ($adres -notmatch '^https://' -or $adres -match '[\s\\\p{Cc}\p{Cf}]' -or
        -not [uri]::TryCreate($adres, [UriKind]::Absolute, [ref]$uri) -or
        -not $uri.IsWellFormedOriginalString() -or -not $uri.Host -or $uri.UserInfo) {
        throw 'Podaj poprawny, bezwzględny adres HTTPS bez danych logowania.'
    }
    while ($true) {
        $etap = 'wybór trybu'
        $tryb = 'Z'
        if (-not $BazaAudytu) { $tryb = Wczytaj-Tryb }
        if ($tryb -in 'C', 'Esc') {
            $zamknietoZMenu = $true
            return 0
        }
        if ($tryb -notin '', 'A', 'Z') {
            Write-Host 'Wybierz A, Enter, Z lub C.' -ForegroundColor Yellow
            continue
        }

        $etap = 'analiza bazy'
        Sprawdz-DostepWylaczny
        $baza = Otworz-Baze 'Read'
        try {
            $limit = Sprawdz-Schemat $baza
            if ($adres.Length -gt $limit) { throw "Adres przekracza limit kolumny WARTOSC ($limit znaków)." }
            $rekordy = @(Odczytaj-Parametry $baza $null)
            $doZmiany = @($rekordy | Where-Object { -not [object]::Equals($_.Wartosc, $adres) })
            Pokaz-Podglad $rekordy $doZmiany
            Pokaz-BrakiPlatnikow $baza
            Write-Host "Adres docelowy: $adres"
            if ($tryb -ne 'Z') {
                Write-Host 'Analiza zakończona. Bez zapisu.' -ForegroundColor Green
                Write-Host ''
                continue
            }
            if ($doZmiany.Count -eq 0) {
                if ($rekordy.Count -eq 0) { Write-Host 'W bazie nie ma rekordów TSL_URL.' }
                else { Write-Host 'Wszystkie rekordy TSL_URL mają już adres docelowy.' }
                return 0
            }
        } finally { $baza.Dispose() }
        break
    }

    $etap = 'blokowanie równoległych aktualizacji w katalogu'
    $katalogBazy = [IO.Path]::GetDirectoryName($sciezka)
    # Nazwany muteks obejmuje wszystkie instancje narzędzia w danym katalogu.
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        $nazwaKatalogu = [Text.Encoding]::Unicode.GetBytes($katalogBazy.ToUpperInvariant())
        $kluczBlokady = [BitConverter]::ToString($sha.ComputeHash($nazwaKatalogu))
    } finally { $sha.Dispose() }
    $blokadaZapisu = [Threading.Mutex]::new($false, "Global\Platnik-TSL-$kluczBlokady")
    try { $uzyskanoBlokade = $blokadaZapisu.WaitOne(0) }
    catch [Threading.AbandonedMutexException] { $uzyskanoBlokade = $true }
    if (-not $uzyskanoBlokade) { throw 'Inna instancja narzędzia aktualizuje bazę w tym katalogu.' }
    $etap = 'tworzenie i weryfikacja kopii zapasowej'
    Sprawdz-DostepWylaczny
    $formatDysku = [IO.DriveInfo]::new([IO.Path]::GetPathRoot($sciezka)).DriveFormat
    # Te systemy plików nie zapisują właściciela ani uprawnień ACL dla pliku.
    $obslugujeAcl = $formatDysku -notin 'FAT', 'FAT32', 'exFAT'
    $atrybuty = [IO.File]::GetAttributes($sciezka)
    if ($atrybuty -band ([IO.FileAttributes]::Encrypted -bor [IO.FileAttributes]::ReadOnly)) {
        throw 'Aktualizacja wymaga pliku do zapisu bez szyfrowania Windows EFS.'
    }
    if ($obslugujeAcl) {
        $sekcjeAcl = [Security.AccessControl.AccessControlSections]'Access,Owner'
        $daclKopii = [IO.File]::GetAccessControl($sciezka, $sekcjeAcl)
        $wzorzecAclOryginalu = $daclKopii.GetSecurityDescriptorSddlForm($sekcjeAcl)
        # Zamrażamy odziedziczone wpisy, aby nowy plik nie pobrał szerszych praw z katalogu.
        $daclKopii.SetAccessRuleProtection($true, $true)
        $wzorzecAclKopii = $daclKopii.GetSecurityDescriptorSddlForm($sekcjeAcl) -replace 'D:PAI', 'D:P'
    }
    $kopia = Zrob-Kopie
    Write-Host "Kopia zweryfikowana: $($kopia.Sciezka) (SHA-256 $($kopia.Hash.Replace('-', '')))" -ForegroundColor Green

    # Jet w trybie wyłącznym nie pozwala skopiować otwartego MDB.
    # Transakcja działa na osobnym pliku, a gotową bazę podstawiamy w jednym kroku.
    $etap = 'przygotowanie bazy roboczej'
    $tymczasowa = [IO.Path]::Combine($katalogBazy,
        ('platnik-tsl-robocza-' + [guid]::NewGuid().ToString('N') + '.mdb'))
    $wyjscieRobocze = Nowy-PlikMdb $tymczasowa
    $robocza = $tymczasowa
    $wyjscieRobocze.Dispose()
    if ($obslugujeAcl) {
        # Plik roboczy jest jeszcze pusty. Przed zapisaniem danych
        # odtwarzamy dziedziczenie oryginału i sprawdzamy właściciela oraz DACL.
        $rawAcl = [Security.AccessControl.RawSecurityDescriptor]::new($wzorzecAclOryginalu)
        if (-not ($rawAcl.ControlFlags -band [Security.AccessControl.ControlFlags]::DiscretionaryAclProtected)) {
            for ($i = $rawAcl.DiscretionaryAcl.Count - 1; $i -ge 0; $i--) {
                if ([int]($rawAcl.DiscretionaryAcl[$i].AceFlags) -band [int][Security.AccessControl.AceFlags]::Inherited) {
                    $rawAcl.DiscretionaryAcl.RemoveAce($i)
                }
            }
        }
        $aclDoPodmiany = [Security.AccessControl.FileSecurity]::new()
        $aclDoPodmiany.SetSecurityDescriptorSddlForm(
            $rawAcl.GetSddlForm([Security.AccessControl.AccessControlSections]::Access),
            [Security.AccessControl.AccessControlSections]::Access)
        [IO.File]::SetAccessControl($robocza, $aclDoPodmiany)
        # Znacznik AI informuje, że Windows przeliczył dziedziczenie tej samej DACL.
        $aclPoPrzygotowaniu = [IO.File]::GetAccessControl($robocza, $sekcjeAcl).GetSecurityDescriptorSddlForm($sekcjeAcl)
        if (($aclPoPrzygotowaniu -replace 'D:(P?)AI', 'D:$1') -cne ($wzorzecAclOryginalu -replace 'D:(P?)AI', 'D:$1')) {
            throw 'Nie udało się przygotować identycznych uprawnień pliku do podmiany.'
        }
    }
    $zrodloKopii = [IO.File]::Open($kopia.Sciezka, 'Open', 'Read', 'Read')
    try {
        $wyjscieRobocze = [IO.File]::Open($robocza, 'Open', 'Write', 'None')
        try { $zrodloKopii.CopyTo($wyjscieRobocze) }
        finally { $wyjscieRobocze.Dispose() }
    } finally { $zrodloKopii.Dispose() }
    if ((Get-FileHash -LiteralPath $robocza -Algorithm SHA256).Hash -cne $kopia.Hash.Replace('-', '')) {
        throw 'Niezgodna suma SHA-256 pliku roboczego.'
    }
    $baza = Otworz-Baze 'Share Exclusive' $robocza
    try {
        $limitRoboczy = Sprawdz-Schemat $baza
        $podgladRoboczy = @(Odczytaj-Parametry $baza $null)
        if ($limitRoboczy -ne $limit -or $podgladRoboczy.Count -ne $rekordy.Count) {
            throw 'Baza zmieniła się od wyświetlenia podglądu.'
        }
        for ($i = 0; $i -lt $rekordy.Count; $i++) {
            if ($podgladRoboczy[$i].Id -ne $rekordy[$i].Id -or
                -not [object]::Equals($podgladRoboczy[$i].Wartosc, $rekordy[$i].Wartosc)) {
                throw 'Baza zmieniła się od wyświetlenia podglądu.'
            }
        }

        $etap = 'aktualizacja w transakcji'
        $transakcja = $baza.BeginTransaction()
        try {
            Aktualizuj-Parametry $baza $transakcja $doZmiany $limit
            Sprawdz-Wynik $rekordy @(Odczytaj-Parametry $baza $transakcja)
            $transakcja.Commit()
        } catch {
            try {
                $transakcja.Rollback()
                Write-Host 'Transakcja wycofana.' -ForegroundColor Yellow
            } catch {
                $etap = 'aktualizacja w transakcji (nie udało się potwierdzić wycofania w pliku roboczym)'
            }
            throw
        } finally { $transakcja.Dispose() }
    } finally { $baza.Dispose() }

    $etap = 'weryfikacja pliku roboczego po zatwierdzeniu'
    $baza = Otworz-Baze 'Read' $robocza
    try { Sprawdz-Wynik $rekordy @(Odczytaj-Parametry $baza $null) }
    finally { $baza.Dispose() }

    $etap = 'podmiana bazy'
    Sprawdz-DostepWylaczny
    # Uchwyt blokuje otwarcie oryginału do zapisu aż do podmiany.
    # File.Replace wymaga współdzielenia odczytu i usuwania uchwytu docelowego.
    $udostepnianie = [IO.FileShare]::Read -bor [IO.FileShare]::Delete
    $oryginal = [IO.File]::Open($sciezka, 'Open', 'Read', $udostepnianie)
    try {
        $sha = [Security.Cryptography.SHA256]::Create()
        try { $aktualnyHash = [BitConverter]::ToString($sha.ComputeHash($oryginal)) }
        finally { $sha.Dispose() }
        if ($aktualnyHash -cne $kopia.Hash) {
            throw 'Oryginał zmienił się od wykonania kopii. Uruchom narzędzie ponownie.'
        }
        if ($obslugujeAcl) {
            if ($oryginal.GetAccessControl().GetSecurityDescriptorSddlForm($sekcjeAcl) -cne $wzorzecAclOryginalu) {
                throw 'Uprawnienia oryginału zmieniły się od wykonania kopii.'
            }
            $aclRoboczej = [IO.File]::GetAccessControl($robocza, $sekcjeAcl).GetSecurityDescriptorSddlForm($sekcjeAcl)
            if (($aclRoboczej -replace 'D:(P?)AI', 'D:$1') -cne ($wzorzecAclOryginalu -replace 'D:(P?)AI', 'D:$1')) {
                throw 'Uprawnienia pliku roboczego zmieniły się podczas aktualizacji.'
            }
        }
        $oryginalPoPodmianie = "$($kopia.Sciezka).oryginal.mdb"
        if ([IO.File]::Exists($oryginalPoPodmianie) -or [IO.Directory]::Exists($oryginalPoPodmianie)) {
            throw 'Ścieżka odzyskiwania jest już zajęta.'
        }
        $rozpoczetoPodmiane = $true
        Write-Host "Oryginał na czas podmiany: $oryginalPoPodmianie"
        try { [IO.File]::Replace($robocza, $sciezka, $oryginalPoPodmianie, $false) }
        catch {
            $numer = $_.Exception.GetBaseException().HResult -band 0xffff
            if ($numer -in 1, 50, 120) {
                throw 'System plików nie obsłużył bezpiecznej podmiany. Skopiuj bazę na lokalny dysk NTFS i ponów próbę na tej kopii.'
            }
            if ($numer -in 1175, 1176, 1177) {
                throw "Windows przerwał podmianę (kod $numer). Postępuj według procedury odzyskiwania w README."
            }
            throw
        }
        $zatwierdzono = $true
        $robocza = $null
    } finally { $oryginal.Dispose() }

    $etap = 'weryfikacja po ponownym otwarciu bazy'
    if ($obslugujeAcl) {
        $prawaPo = [IO.File]::GetAccessControl($sciezka, $sekcjeAcl)
        $aclPoPodmianie = $prawaPo.GetSecurityDescriptorSddlForm($sekcjeAcl) -replace 'D:(P?)AI', 'D:$1'
        if ($aclPoPodmianie -cne ($wzorzecAclOryginalu -replace 'D:(P?)AI', 'D:$1')) {
            throw 'Podmieniona baza ma inne uprawnienia lub właściciela.'
        }
    }
    $baza = Otworz-Baze 'Read'
    try {
        $null = Sprawdz-Schemat $baza
        Sprawdz-Wynik $rekordy @(Odczytaj-Parametry $baza $null)
    } finally { $baza.Dispose() }
    try { [IO.File]::Delete($oryginalPoPodmianie) }
    catch { Write-Host "Zachowano plik poprzedniego oryginału: $oryginalPoPodmianie" -ForegroundColor Yellow }
    Write-Host "Zmienione rekordy: $($doZmiany.Count). Weryfikacja po zapisie pomyślna." -ForegroundColor Green
    return 0
} catch {
    $blad = $_.Exception.GetBaseException()
    $opis = switch ($blad) {
        { $_ -is [Data.OleDb.OleDbException] } {
            'Jet odrzucił operację. Sprawdź strukturę bazy, ograniczenia i uprawnienia.'
            break
        }
        { $_ -is [IO.PathTooLongException] } {
            'Ścieżka pliku jest za długa.'
            break
        }
        { $_ -is [UnauthorizedAccessException] } {
            'Brak wymaganych uprawnień do pliku, katalogu lub blokady aktualizacji.'
            break
        }
        { $_ -is [IO.IOException] } {
            'Nie udało się wykonać operacji na pliku. Sprawdź blokady, wolne miejsce i dostępność katalogu.'
            break
        }
        { $_ -is [Management.Automation.RuntimeException] } { $_.Message; break }
        default { 'Nieoczekiwany błąd systemowy ({0}).' -f $_.GetType().Name }
    }
    Write-Host "Błąd ($etap): $opis" -ForegroundColor Red
    if ($kopia) { Write-Host "Kopia zapasowa: $($kopia.Sciezka)" }
    if ($rozpoczetoPodmiane) {
        Write-Host "Ścieżka odzyskiwania oryginału: $oryginalPoPodmianie" -ForegroundColor Yellow
        Write-Host 'Pozostaw pliki na miejscu. Instrukcja odzyskiwania znajduje się w README.' -ForegroundColor Yellow
    }
    if ($zatwierdzono) {
        Write-Host 'Zapis zatwierdzono, ale końcowa weryfikacja nie powiodła się.' -ForegroundColor Yellow
        return 3
    }
    return 2
} finally {
    if ($robocza -and -not $rozpoczetoPodmiane) {
        try { [IO.File]::Delete($robocza) }
        catch { Write-Host "Nie udało się usunąć pliku roboczego: $robocza" -ForegroundColor Yellow }
    }
    if ($null -ne $blokadaZapisu) {
        if ($uzyskanoBlokade) { $blokadaZapisu.ReleaseMutex() }
        $blokadaZapisu.Dispose()
    }
    if ($null -ne $haslo -and -not $BazaAudytu) { $haslo.Dispose() }
    if (-not $BazaAudytu -and -not $zamknietoZMenu -and -not [Console]::IsInputRedirected) {
        Write-Host ''
        Write-Host 'Naciśnij Enter, aby zamknąć.' -NoNewline
        $null = [Console]::ReadLine()
    }
}
