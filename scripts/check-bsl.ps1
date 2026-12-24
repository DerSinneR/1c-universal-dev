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
|(?<ObjectVariable>(?<![\w.])(?<Name>\w+)\s*=\s*\w+(?:\s*\.\s*\w+(?:\s*\([^()]*\))?)*?\s*\.\s*(?:ПолучитьОбъект|GetObject)\s*\(\s*\)\s*;)
|(?<ObjectChain>\.\s*(?:ПолучитьОбъект|GetObject)\s*\(\s*\)\s*\.\s*\w+\b(?!\s*\())
|(?<Dynamic>(?<![\w.]|\.\s+)(?:(?:Выполнить|Execute)\b|(?:Вычислить|Eval)\s*\())
'@, ($options -bor [System.Text.RegularExpressions.RegexOptions]::IgnorePatternWhitespace))

$messages = @{
    'QUERY-IN-LOOP' = 'Выполнение запроса внутри цикла может многократно обращаться к СУБД; проверьте возможность пакетного запроса или переноса выполнения.'
    'OBJECT-READ-ONLY' = 'ПолучитьОбъект() читает объект целиком, а в этом методе видно только чтение его реквизитов; проверьте, не достаточно ли запроса нужных полей.'
    'DYNAMIC-EXECUTION' = 'Найдено динамическое выполнение кода; проверьте допустимость, источник текста и возможность безопасной альтернативы.'
    'EMPTY-EXCEPTION' = 'Блок Исключение выглядит пустым; проверьте, не теряется ли причина ошибки.'
}

$methodEndRegex = [regex]::new('(?<![\w.])(?:КонецПроцедуры|КонецФункции|EndProcedure|EndFunction)\b', $options)

# Истина, только если после получения объекта видно лишь чтение его реквизитов.
# Вызов метода объекта, запись движений, передача или возврат переменной означают, что объект может быть нужен.
function Test-ReadOnlyUse {
    param([string]$Code, [int]$Start, [string]$Name)

    $end = $methodEndRegex.Match($Code, $Start)
    $length = $(if ($end.Success) { $end.Index } else { $Code.Length }) - $Start
    $scope = $Code.Substring($Start, $length)
    $variable = '(?<![\w.]|\.\s+)' + [regex]::Escape($Name) + '\b'

    if ([regex]::IsMatch($scope, "$variable\s*\.\s*\w+\s*\(", $options)) { return $false }
    if ([regex]::IsMatch($scope, "$variable(?:\s*\.\s*\w+)+?\s*\.\s*(?:Записать|Write)\s*\(", $options)) { return $false }
    if ([regex]::IsMatch($scope, "$variable(?!\s*(?:\.|\[|=|<>))", $options)) { return $false }
    return [regex]::IsMatch($scope, "$variable\s*[.\[]", $options)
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
        elseif ($token.Groups['ObjectChain'].Success) { $rule = 'OBJECT-READ-ONLY' }
        elseif ($token.Groups['ObjectVariable'].Success) {
            if (Test-ReadOnlyUse $code ($token.Index + $token.Length) $token.Groups['Name'].Value) { $rule = 'OBJECT-READ-ONLY' }
        }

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
