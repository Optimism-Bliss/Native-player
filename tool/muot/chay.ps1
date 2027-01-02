param([string]$canh, [int]$luot)
New-Item -ItemType Directory -Force kq | Out-Null
if (",$canh," -like '*,tai,*') {
  $srv = Start-Process -PassThru -WindowStyle Hidden node -ArgumentList 'tool/muot/dl/srv.js', '18080', '0', '1200', '40'; Start-Sleep 2
  $env:BENCH_DL = 'http://127.0.0.1:18080/s/film'
}
for ($i = 1; $i -le $luot; $i++) { foreach ($v in $(if ($i % 2) { 'goc', 'moi' } else { 'moi', 'goc' })) {
  $env:BENCH_BIG = "$PWD\tool\muot\film1080.mkv"; $env:BENCH = $canh; $env:BENCH_FILE = "$PWD\film.mkv"; $env:BENCH_OUT = "$PWD\kq\$v.$i.json"; $env:BENCH_LOG = "$PWD\kq\$v.$i.txt"
  $p = Start-Process -PassThru -FilePath (Get-ChildItem "ra-$v\*.exe" | Select-Object -First 1).FullName -RedirectStandardOutput "kq\$v.$i.out" -RedirectStandardError "kq\$v.$i.err"
  if (-not $p.WaitForExit(600000)) { $p.Kill(); "het gio" }
  "== $v luot ${i}: thoat $($p.ExitCode)"; if (Test-Path $env:BENCH_LOG) { Get-Content $env:BENCH_LOG }
} }
if ($srv) { $srv.Kill() }
