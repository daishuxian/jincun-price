# 积存金价格抓取（免费云端原型用）
# 依次尝试：工商银行公开行情页 → 上海黄金交易所官方分时 → 新浪沪金报价
# 结果写到当前目录的 price.json

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 -bor [Net.SecurityProtocolType]::Tls11

$UA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Safari/537.36"

function Get-TextGbk($url) {
    $req = [Net.HttpWebRequest]::Create($url)
    $req.UserAgent = $UA
    $req.Timeout = 15000
    $req.ReadWriteTimeout = 15000
    $resp = $req.GetResponse()
    $stream = $resp.GetResponseStream()
    $reader = New-Object System.IO.StreamReader($stream, [Text.Encoding]::GetEncoding("GB18030"))
    $txt = $reader.ReadToEnd()
    $reader.Close(); $resp.Close()
    return $txt
}

function Get-Text($url, $referer) {
    $headers = @{ "User-Agent" = $UA }
    if ($referer) { $headers["Referer"] = $referer }
    $r = Invoke-WebRequest -Uri $url -Headers $headers -TimeoutSec 15 -UseBasicParsing
    return $r.Content
}

function Id-Val($html, $idPrefix) {
    $m = [regex]::Match($html, 'id="' + $idPrefix + '[^"]*"[^>]*>\s*([0-9]+(?:\.[0-9]+)?)')
    if ($m.Success) { return [double]$m.Groups[1].Value }
    return 0
}

# 统一用北京时间（GitHub 的机器在 UTC 时区，直接取当地时间会差 8 小时）
function Get-BeijingTime {
    $utc = [DateTime]::UtcNow
    foreach ($id in @("China Standard Time", "Asia/Shanghai")) {
        try { return [TimeZoneInfo]::ConvertTimeFromUtc($utc, [TimeZoneInfo]::FindSystemTimeZoneById($id)) } catch { }
    }
    return $utc.AddHours(8)
}

$result = [ordered]@{
    updated = (Get-BeijingTime).ToString("yyyy-MM-dd HH:mm:ss")
    source  = ""
    buy     = 0
    low     = 0
    high    = 0
    redeem  = 0
    ok      = $false
    note    = ""
}

# 1) 工商银行
try {
    $html = Get-TextGbk "https://icbcphp.icbc.com.cn/icbc/newperbank/perbank3/gold/goldaccrual_query_out.jsp"
    $buy = Id-Val $html "activeprice_"
    if ($buy -gt 0) {
        $result.source = "工商银行"
        $result.buy = $buy
        $result.low = Id-Val $html "lowprice_"
        $result.high = Id-Val $html "highprice_"
        $result.redeem = Id-Val $html "sellprice_"
        $result.ok = $true
    } else {
        $result.note = "工行页面结构变了，未取到价格"
    }
} catch {
    $result.note = "工行不可用: " + $_.Exception.Message
}

# 2) 上海黄金交易所官方分时
if (-not $result.ok) {
    try {
        $j = Get-Text "https://www.sge.com.cn/graph/quotations" "https://www.sge.com.cn/"
        $now = [regex]::Match($j, '"now":"?([0-9.]+)"?')
        $mn = [regex]::Match($j, '"min":"?([0-9.]+)"?')
        $mx = [regex]::Match($j, '"max":"?([0-9.]+)"?')
        if ($now.Success -and [double]$now.Groups[1].Value -gt 0) {
            $result.source = "上海黄金交易所"
            $result.buy = [double]$now.Groups[1].Value
            if ($mn.Success) { $result.low = [double]$mn.Groups[1].Value }
            if ($mx.Success) { $result.high = [double]$mx.Groups[1].Value }
            $result.ok = $true
            $result.note = "工行不可用，已切上金所"
        }
    } catch {
        $result.note += " | 上金所不可用: " + $_.Exception.Message
    }
}

# 3) 新浪沪金
if (-not $result.ok) {
    try {
        $t = Get-Text "https://hq.sinajs.cn/list=nf_AU0" "https://finance.sina.com.cn"
        $m = [regex]::Match($t, '"([^"]+)"')
        if ($m.Success) {
            $f = $m.Groups[1].Value.Split(",")
            if ($f.Length -gt 8) {
                $result.source = "新浪沪金"
                $result.buy = [double]$f[8]
                $result.ok = $true
                $result.note = "工行、上金所都不可用，已切新浪"
            }
        }
    } catch {
        $result.note += " | 新浪不可用: " + $_.Exception.Message
    }
}

$json = $result | ConvertTo-Json -Depth 3
$out = Join-Path $PSScriptRoot "price.json"

# 失败时不要覆盖上一次的好数据，只在 ok 或文件不存在时写
if ($result.ok -or -not (Test-Path $out)) {
    if (-not $result.ok) {
        $result.note = "全部数据源失败: " + $result.note
        $json = $result | ConvertTo-Json -Depth 3
    }
    [System.IO.File]::WriteAllText($out, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host "写入成功: $($result.source) $($result.buy)"
} else {
    Write-Host "全部失败，保留原 price.json: $($result.note)"
}

if (-not $result.ok) {
    Write-Host "本次全部数据源失败，保留上一次的价格"
    exit 0
}