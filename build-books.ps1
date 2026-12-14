# build-books.ps1
# Reads catalog.json and compiles all configured + auto-discovered .json and .docx stories
# (from repository root or stories/ subfolders) into standalone books-data.js.

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

function Normalize-CoverTheme([string]$theme) {
    if (-not $theme) { return "cover-default" }
    if ($theme.StartsWith("cover-")) { return $theme }
    return "cover-$theme"
}

function Parse-JsonBook {
    param(
        [string]$FilePath,
        [string]$RelativeSourcePath,
        [string]$BookId,
        [string]$UniverseId,
        [string]$SeriesTitle,
        [string]$BookTitle,
        [string]$BookSubtitle,
        [string]$VolumeLabel,
        [string]$Emblem,
        [string]$CoverTheme,
        [string]$Badge,
        [bool]$Locked = $false,
        [string]$PasscodeHash = ""
    )

    $resolved = (Resolve-Path $FilePath).Path
    $fileInfo = Get-Item $resolved
    $rawText = [System.IO.File]::ReadAllText($resolved, [System.Text.Encoding]::UTF8)
    $src = $rawText | ConvertFrom-Json

    $chapters = New-Object System.Collections.Generic.List[object]
    $totalWords = 0
    $seq = 0

    foreach ($ch in $src.chapters) {
        $seq++
        $paras = @($ch.paragraphs)
        $wc = 0
        if ($null -ne $ch.wordCount -and [int]$ch.wordCount -gt 0) {
            $wc = [int]$ch.wordCount
        } else {
            foreach ($p in $paras) {
                if ($p -and -not $p.StartsWith('<hr')) {
                    $plain = [regex]::Replace([string]$p, '<[^>]+>', '')
                    $wc += ($plain -split '\s+' | Where-Object { $_ -ne '' }).Count
                }
            }
        }
        $totalWords += $wc
        $chapters.Add([ordered]@{
            num        = $seq
            title      = if ($ch.title) { [string]$ch.title } else { "Chapter $seq" }
            wordCount  = $wc
            paragraphs = $paras
        })
    }

    $resolvedId = if ($BookId) { $BookId } elseif ($src.id) { [string]$src.id } else { Slugify-Id ([System.IO.Path]::GetFileNameWithoutExtension($fileInfo.Name)) }
    $resolvedUni = if ($UniverseId) { $UniverseId } elseif ($src.universe) { [string]$src.universe } else { "other" }
    $resolvedSeries = if ($SeriesTitle) { $SeriesTitle } elseif ($src.series) { [string]$src.series } else { "" }
    $resolvedTitle = if ($BookTitle) { $BookTitle } elseif ($src.title) { [string]$src.title } else { [System.IO.Path]::GetFileNameWithoutExtension($fileInfo.Name) }
    $resolvedSub = if ($BookSubtitle) { $BookSubtitle } elseif ($src.subtitle) { [string]$src.subtitle } else { "" }
    $resolvedVol = if ($VolumeLabel) { $VolumeLabel } elseif ($src.volumeLabel) { [string]$src.volumeLabel } else { "STORY" }
    $resolvedEmblem = if ($Emblem) { $Emblem } elseif ($src.emblem) { [string]$src.emblem } else { [string][char]0x2726 }
    $rawTheme = if ($CoverTheme) { $CoverTheme } elseif ($src.coverTheme) { [string]$src.coverTheme } else { "cover-default" }
    $resolvedTheme = Normalize-CoverTheme $rawTheme
    $resolvedBadge = if ($Badge) { $Badge } elseif ($src.badge) { [string]$src.badge } else { "Story" }

    $bookObj = [ordered]@{
        id           = $resolvedId
        universe     = $resolvedUni
        series       = $resolvedSeries
        title        = $resolvedTitle
        subtitle     = $resolvedSub
        volumeLabel  = $resolvedVol
        emblem       = $resolvedEmblem
        coverTheme   = $resolvedTheme
        badge        = $resolvedBadge
        sourceFile   = $RelativeSourcePath
        lastModified = $fileInfo.LastWriteTimeUtc.ToString("o")
        fileSize     = $fileInfo.Length
        wordCount    = $totalWords
        chapterCount = $chapters.Count
        locked       = $Locked
        chapters     = $chapters
    }

    if ($Locked -and $PasscodeHash) {
        $bookObj["passcodeHash"] = $PasscodeHash
    }

    return $bookObj
}

function Escape-Html([string]$text) {
    if (-not $text) { return "" }
    $t = $text.Replace('&', '&amp;').Replace('<', '&lt;').Replace('>', '&gt;').Replace('"', '&quot;')
    # Convert any literal **bold** markdown left in text
    $t = [regex]::Replace($t, '\*\*(.+?)\*\*', '<strong>$1</strong>')
    return $t
}

function Slugify-Id([string]$text) {
    $slug = $text.ToLowerInvariant()
    $slug = [regex]::Replace($slug, '[^a-z0-9]+', '-')
    $slug = $slug.Trim('-')
    if (-not $slug) { $slug = "story-" + [guid]::NewGuid().ToString("N").Substring(0, 8) }
    return $slug
}

function Infer-Universe([string]$relPath, [string]$fileName) {
    $combined = ($relPath + " " + $fileName).ToLowerInvariant()
    if ($combined -match 'marvel|avengers|spider-man|spiderman|iron\s*man|x-men|thor|captain\s*america|mcu|loki|deadpool') {
        return "marvel"
    }
    if ($combined -match 'harry\s*potter|hogwarts|wizarding|potter') {
        return "harry-potter"
    }
    return "other"
}

function Parse-DocxBook {
    param(
        [string]$FilePath,
        [string]$RelativeSourcePath,
        [string]$BookId,
        [string]$UniverseId,
        [string]$SeriesTitle,
        [string]$BookTitle,
        [string]$BookSubtitle,
        [string]$VolumeLabel,
        [string]$Emblem,
        [string]$CoverTheme,
        [string]$Badge,
        [bool]$Locked = $false,
        [string]$PasscodeHash = ""
    )

    $resolved = (Resolve-Path $FilePath).Path
    $fileInfo = Get-Item $resolved
    $zip = [System.IO.Compression.ZipFile]::OpenRead($resolved)
    $entry = $zip.GetEntry('word/document.xml')
    $reader = New-Object System.IO.StreamReader($entry.Open(), [System.Text.Encoding]::UTF8)
    [xml]$xml = $reader.ReadToEnd()
    $reader.Close()
    $zip.Dispose()

    $ns = New-Object System.Xml.XmlNamespaceManager($xml.NameTable)
    $ns.AddNamespace('w', 'http://schemas.openxmlformats.org/wordprocessingml/2006/main')

    $paras = $xml.SelectNodes('//w:p', $ns)
    $chapters = New-Object System.Collections.Generic.List[object]
    $currentChapter = $null
    $totalWords = 0

    foreach ($p in $paras) {
        $runs = $p.SelectNodes('.//w:r', $ns)
        if ($runs.Count -eq 0) { continue }

        $plainParts = New-Object System.Collections.Generic.List[string]
        $htmlParts = New-Object System.Collections.Generic.List[string]

        $pPrBold = $null -ne $p.SelectSingleNode('w:pPr/w:rPr/w:b', $ns)
        $pPrItalic = $null -ne $p.SelectSingleNode('w:pPr/w:rPr/w:i', $ns)

        foreach ($r in $runs) {
            $tNodes = $r.SelectNodes('w:t', $ns)
            $rText = ($tNodes | ForEach-Object { $_.InnerText }) -join ''
            if (-not $rText) { continue }
            $plainParts.Add($rText)

            $escaped = Escape-Html $rText
            $isBold = $pPrBold -or ($null -ne $r.SelectSingleNode('w:rPr/w:b', $ns))
            $isItalic = $pPrItalic -or ($null -ne $r.SelectSingleNode('w:rPr/w:i', $ns))

            if ($isBold -and $isItalic) {
                $htmlParts.Add("<strong><em>$escaped</em></strong>")
            } elseif ($isBold) {
                $htmlParts.Add("<strong>$escaped</strong>")
            } elseif ($isItalic) {
                $htmlParts.Add("<em>$escaped</em>")
            } else {
                $htmlParts.Add($escaped)
            }
        }

        $plainText = ($plainParts -join '').Trim()
        if (-not $plainText) { continue }

        # Skip document-level title header or LLM transition meta-lines
        if ($plainText -match '^(Harry Potter:\s*Fanfiction|Book 2:\s*The Next Generation)$') { continue }
        if ($plainText -match '^(Here is the (next chapter|continuation)|\[END OF CHAPTER\])') { continue }

        # Check if this paragraph is a Chapter heading
        if ($plainText -match '^(?:\*\*|\s)*Chapter\s+(\d+)\s*:\s*(.+?)(?:\*\*|\s)*$') {
            $origNum = [int]$Matches[1]
            $chapTitle = $Matches[2].Trim()
            $seqNum = $chapters.Count + 1

            $currentChapter = [ordered]@{
                num        = $seqNum
                origNum    = $origNum
                title      = $chapTitle
                wordCount  = 0
                paragraphs = New-Object System.Collections.Generic.List[string]
            }
            $chapters.Add($currentChapter)
            continue
        }

        if ($null -eq $currentChapter) {
            $currentChapter = [ordered]@{
                num        = 1
                origNum    = 1
                title      = "Prologue"
                wordCount  = 0
                paragraphs = New-Object System.Collections.Generic.List[string]
            }
            $chapters.Add($currentChapter)
        }

        # Merge adjacent strong/em tags for cleaner HTML
        $paraHtml = ($htmlParts -join '').Trim()
        $paraHtml = $paraHtml.Replace('</strong><strong>', '').Replace('</em><em>', '')

        # Count words
        $words = ($plainText -split '\s+' | Where-Object { $_ -ne '' }).Count
        $currentChapter.wordCount += $words
        $totalWords += $words

        # Check if scene divider
        if ($plainText -match '^(\*\s*\*\s*\*|---+|\~\~\~+)$') {
            $currentChapter.paragraphs.Add('<hr class="scene-break" />')
        } else {
            $currentChapter.paragraphs.Add($paraHtml)
        }
    }

    $bookObj = [ordered]@{
        id           = $BookId
        universe     = $UniverseId
        series       = $SeriesTitle
        title        = $BookTitle
        subtitle     = $BookSubtitle
        volumeLabel  = $VolumeLabel
        emblem       = $Emblem
        coverTheme   = $CoverTheme
        badge        = $Badge
        sourceFile   = $RelativeSourcePath
        lastModified = $fileInfo.LastWriteTimeUtc.ToString("o")
        fileSize     = $fileInfo.Length
        wordCount    = $totalWords
        chapterCount = $chapters.Count
        locked       = $Locked
        chapters     = $chapters
    }

    if ($Locked -and $PasscodeHash) {
        $bookObj["passcodeHash"] = $PasscodeHash
    }

    return $bookObj
}

$rootDir = if ($PSScriptRoot) { $PSScriptRoot } else { $PWD.Path }
$catalogPath = Join-Path $rootDir "catalog.json"

if (Test-Path $catalogPath) {
    $catalog = Get-Content $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json
} else {
    $catalog = [pscustomobject]@{
        siteTitle    = "The Multiverse Archives"
        siteSubtitle = "Unofficial Multi-Fandom Fan Fiction Library - Wizarding World, Marvel & Beyond"
        universes    = [pscustomobject]@{}
        books        = @()
    }
}

$booksList = New-Object System.Collections.Generic.List[object]
$seenFiles = @{}

# 1. Process explicitly configured books from catalog.json
foreach ($entry in $catalog.books) {
    $relSource = ($entry.sourceFile -replace '\\', '/')
    $fullPath = Join-Path $rootDir $entry.sourceFile
    if (-not (Test-Path $fullPath)) {
        Write-Warning "Skipping missing file from catalog.json: $relSource"
        continue
    }

    $seenFiles[(Resolve-Path $fullPath).Path.ToLowerInvariant()] = $true
    $universeId = if ($entry.universe) { $entry.universe } else { "other" }
    $uniMeta = $catalog.universes.$universeId
    $emblem = if ($entry.emblem) { $entry.emblem } elseif ($uniMeta -and $uniMeta.icon) { $uniMeta.icon } else { [string][char]0x2726 }
    $rawCover = if ($entry.coverTheme) { $entry.coverTheme } elseif ($uniMeta -and $uniMeta.coverTheme) { $uniMeta.coverTheme } else { "cover-default" }
    $coverTheme = Normalize-CoverTheme $rawCover
    $volLabel = if ($entry.volumeLabel) { $entry.volumeLabel } else { "STORY" }
    $isLocked = [bool]$entry.locked
    $passHash = if ($entry.passcodeHash) { [string]$entry.passcodeHash } else { "" }

    Write-Host "Loading $($entry.title) [$universeId] ($relSource)..."
    if ($fullPath -match '\.json$') {
        $parsed = Parse-JsonBook `
            -FilePath $fullPath `
            -RelativeSourcePath $relSource `
            -BookId $entry.id `
            -UniverseId $universeId `
            -SeriesTitle ([string]$entry.series) `
            -BookTitle $entry.title `
            -BookSubtitle ([string]$entry.subtitle) `
            -VolumeLabel $volLabel `
            -Emblem $emblem `
            -CoverTheme $coverTheme `
            -Badge ([string]$entry.badge) `
            -Locked $isLocked `
            -PasscodeHash $passHash
    } else {
        $parsed = Parse-DocxBook `
            -FilePath $fullPath `
            -RelativeSourcePath $relSource `
            -BookId $entry.id `
            -UniverseId $universeId `
            -SeriesTitle ([string]$entry.series) `
            -BookTitle $entry.title `
            -BookSubtitle ([string]$entry.subtitle) `
            -VolumeLabel $volLabel `
            -Emblem $emblem `
            -CoverTheme $coverTheme `
            -Badge ([string]$entry.badge) `
            -Locked $isLocked `
            -PasscodeHash $passHash
    }

    Write-Host "  -> Chapters: $($parsed.chapterCount), Words: $($parsed.wordCount)"
    $booksList.Add($parsed)
}

# 2. Auto-discover any other .json (under stories/) or .docx files in root or stories/ subfolders
$storiesDir = Join-Path $rootDir "stories"
$discoveredFiles = @(Get-ChildItem -Path $rootDir -Filter "*.docx" -File)
if (Test-Path $storiesDir) {
    $discoveredFiles += @(Get-ChildItem -Path $storiesDir -Filter "*.json" -File -Recurse)
    $discoveredFiles += @(Get-ChildItem -Path $storiesDir -Filter "*.docx" -File -Recurse)
}

foreach ($file in $discoveredFiles) {
    # Ignore Word temp lock files (~$...)
    if ($file.Name.StartsWith('~$')) { continue }
    $resolvedKey = $file.FullName.ToLowerInvariant()
    if ($seenFiles.ContainsKey($resolvedKey)) { continue }
    $seenFiles[$resolvedKey] = $true

    $relSource = $file.FullName.Substring($rootDir.Length).TrimStart('\', '/') -replace '\\', '/'
    $universeId = Infer-Universe $relSource $file.Name
    $uniMeta = $catalog.universes.$universeId

    $baseTitle = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
    $isWip = $baseTitle -match '\(WIP\)|\bWIP\b'
    $cleanTitle = ($baseTitle -replace '\s*\(WIP\)\s*', '').Trim()
    $badge = if ($isWip) { "Work in Progress" } else { "Story" }
    $bookId = Slugify-Id $cleanTitle
    $emblem = if ($uniMeta -and $uniMeta.icon) { $uniMeta.icon } else { [string][char]0x2726 }
    $rawDiscTheme = if ($uniMeta -and $uniMeta.coverTheme) { $uniMeta.coverTheme } else { "cover-default" }
    $coverTheme = Normalize-CoverTheme $rawDiscTheme
    $sub = if ($uniMeta -and $uniMeta.name) { "$($uniMeta.name) Fan Fiction" } else { "Fan Fiction" }

    Write-Host "Auto-discovered story: $cleanTitle [$universeId] ($relSource)..."
    if ($file.Extension -ieq '.json') {
        $parsed = Parse-JsonBook `
            -FilePath $file.FullName `
            -RelativeSourcePath $relSource `
            -BookId "" `
            -UniverseId $universeId `
            -SeriesTitle "" `
            -BookTitle "" `
            -BookSubtitle "" `
            -VolumeLabel "" `
            -Emblem $emblem `
            -CoverTheme $coverTheme `
            -Badge "" `
            -Locked $false `
            -PasscodeHash ""
    } else {
        $parsed = Parse-DocxBook `
            -FilePath $file.FullName `
            -RelativeSourcePath $relSource `
            -BookId $bookId `
            -UniverseId $universeId `
            -SeriesTitle "" `
            -BookTitle $cleanTitle `
            -BookSubtitle $sub `
            -VolumeLabel "CHRONICLE" `
            -Emblem $emblem `
            -CoverTheme $coverTheme `
            -Badge $badge `
            -Locked $false `
            -PasscodeHash ""
    }

    Write-Host "  -> Chapters: $($parsed.chapterCount), Words: $($parsed.wordCount)"
    $booksList.Add($parsed)
}

$payload = [ordered]@{
    siteTitle    = if ($catalog.siteTitle) { $catalog.siteTitle } else { "The Multiverse Archives" }
    siteSubtitle = if ($catalog.siteSubtitle) { $catalog.siteSubtitle } else { "Unofficial Multi-Fandom Fan Fiction Library" }
    universes    = $catalog.universes
    generatedAt  = (Get-Date).ToUniversalTime().ToString("o")
    books        = $booksList
}

$json = $payload | ConvertTo-Json -Depth 10 -Compress
$jsContent = "window.BOOKS_DATA = $json;`n"
$outPath = Join-Path $rootDir "books-data.js"
$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText($outPath, $jsContent, $utf8NoBom)
Write-Host "Saved books-data.js ($(([System.IO.FileInfo]$outPath).Length) bytes)"
