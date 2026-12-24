[CmdletBinding()]
param()

# Сравнивает срабатывания check-bsl.ps1 с метками "// EXPECT: ПРАВИЛО" в tests/check-bsl-cases.bsl.
$ErrorActionPreference = 'Stop'
$cases = Join-Path (Join-Path (Split-Path -Parent $PSScriptRoot) 'tests') 'check-bsl-cases.bsl'

$expected = [System.Collections.Generic.List[string]]::new()
$lines = [System.IO.File]::ReadAllLines($cases)
for ($i = 0; $i -lt $lines.Length; $i++) {
    $match = [regex]::Match($lines[$i], '// EXPECT: (?<rule>[A-Z-]+)\s*$')
    if ($match.Success) { $expected.Add("$($i + 1) $($match.Groups['rule'].Value)") }
}

$actual = @(& (Join-Path $PSScriptRoot 'check-bsl.ps1') $cases | ForEach-Object {
    $match = [regex]::Match($_, ':(?<line>\d+): \[(?<rule>[A-Z-]+)\]')
    if ($match.Success) { "$($match.Groups['line'].Value) $($match.Groups['rule'].Value)" }
})

$missed = @($expected | Where-Object { $actual -notcontains $_ })
$extra = @($actual | Where-Object { $expected -notcontains $_ })
$missed | ForEach-Object { Write-Output "ПРОПУЩЕНО: строка $_" }
$extra | ForEach-Object { Write-Output "ЛИШНЕЕ: строка $_" }

if ($expected.Count -eq 0 -or $missed.Count -gt 0 -or $extra.Count -gt 0) {
    Write-Output 'Тест сканера не пройден.'
    exit 1
}
Write-Output "Тест сканера пройден: ожидаемых срабатываний $($expected.Count), лишних нет."
exit 0
