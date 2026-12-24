[CmdletBinding()]
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Path
)

$ErrorActionPreference = 'Stop'
$resolved = @(Resolve-Path -LiteralPath $Path)
if ($resolved.Count -ne 1) {
    throw 'Укажите один файл .bsl или один каталог.'
}

$target = Get-Item -LiteralPath $resolved[0].Path
if ($target.PSIsContainer) {
    $files = @(Get-ChildItem -LiteralPath $target.FullName -Recurse -File -Filter '*.bsl')
}
elseif ($target.Extension -ieq '.bsl') {
    $files = @($target)
}
else {
    throw 'Путь должен указывать на файл .bsl или каталог с файлами .bsl.'
}

if ($files.Count -eq 0) {
    throw 'В указанном пути не найдены файлы .bsl.'
}

$options = [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant'

# Комментарии, строки (включая многострочные с "|") и литералы дат.
$literalRegex = [regex]::new('//[^\r\n]*|"(?>(?:""|[^"\r\n]|\r?\n(?:[ \t]*(?://[^\r\n]*)?\r?\n)*[ \t]*\|)*)"?|''[^''\r\n]*''?', $options)

# Точка перед словом означает метод или свойство, а не оператор языка.
$tokenRegex = [regex]::new(@'
(?<LoopEnd>(?<![\w.])(?:КонецЦикла|EndDo)\b)
|(?<LoopStart>(?<![\w.])(?:Цикл|Do)\b)
|(?<MethodEnd>(?<![\w.])(?:КонецПроцедуры|КонецФункции|EndProcedure|EndFunction)\b)
|(?<EmptyException>(?<![\w.])(?:Исключение|Except)\b[\s;]*(?:КонецПопытки|EndTry)\b)
|(?<Query>\w*(?:Запрос|Query)\w*\s*\.\s*(?:ВыполнитьПакет|Выполнить|ExecuteBatch|Execute)\s*\()
|(?<GetObject>\.\s*(?:ПолучитьОбъект|GetObject)\s*\()
|(?<Dynamic>(?<![\w.]|\.\s+)(?:(?:Выполнить|Execute)\b|(?:Вычислить|Eval)\s*\())
'@, ($options -bor [System.Text.RegularExpressions.RegexOptions]::IgnorePatternWhitespace))

$messages = @{
    'QUERY-IN-LOOP' = 'Выполнение запроса внутри цикла может многократно обращаться к СУБД; проверьте возможность пакетного запроса или переноса выполнения.'
    'OBJECT-IN-LOOP' = 'Получение объекта внутри цикла читает его целиком; если объект не записывается, проверьте возможность получить данные запросом.'
    'DYNAMIC-EXECUTION' = 'Найдено динамическое выполнение кода; проверьте допустимость, источник текста и возможность безопасной альтернативы.'
    'EMPTY-EXCEPTION' = 'Блок Исключение выглядит пустым; проверьте, не теряется ли причина ошибки.'
}

$maskLiteral = [System.Text.RegularExpressions.MatchEvaluator] {
    param($match)
    # Длина, переносы строк и кавычки сохраняются: номера строк не сбиваются, а строка остаётся видимым выражением.
    [regex]::Replace($match.Value, '[^\r\n"]', ' ')
}

$findings = [System.Collections.Generic.List[object]]::new()
foreach ($file in $files) {
    $code = $literalRegex.Replace([System.IO.File]::ReadAllText($file.FullName), $maskLiteral)
    $loopDepth = 0
    $line = 1
    $position = 0

    foreach ($token in $tokenRegex.Matches($code)) {
        while (($next = $code.IndexOf([char]10, $position)) -ge 0 -and $next -lt $token.Index) {
            $line++
            $position = $next + 1
        }

        $rule = $null
        if ($token.Groups['LoopStart'].Success) { $loopDepth++ }
        elseif ($token.Groups['LoopEnd'].Success) { if ($loopDepth -gt 0) { $loopDepth-- } }
        elseif ($token.Groups['MethodEnd'].Success) { $loopDepth = 0 }
        elseif ($token.Groups['EmptyException'].Success) { $rule = 'EMPTY-EXCEPTION' }
        elseif ($token.Groups['Dynamic'].Success) { $rule = 'DYNAMIC-EXECUTION' }
        elseif ($token.Groups['Query'].Success) { if ($loopDepth -gt 0) { $rule = 'QUERY-IN-LOOP' } }
        elseif ($token.Groups['GetObject'].Success) { if ($loopDepth -gt 0) { $rule = 'OBJECT-IN-LOOP' } }

        if ($rule) {
            $findings.Add([pscustomobject]@{ File = $file.FullName; Line = $line; Rule = $rule })
        }
    }
}

if ($findings.Count -eq 0) {
    Write-Output "Проверено файлов: $($files.Count). Поддерживаемые паттерны не найдены."
}
else {
    foreach ($finding in $findings) {
        Write-Output "$($finding.File):$($finding.Line): [$($finding.Rule)] $($messages[$finding.Rule])"
    }
    Write-Output "Проверено файлов: $($files.Count). Кандидатов на ревью: $($findings.Count)."
}

Write-Output 'Это эвристический сканер: возможны пропуски и ложные срабатывания. Результаты требуют ручной проверки.'
