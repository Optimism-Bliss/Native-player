param([string]$canh, [int]$luot)
New-Item -ItemType Directory -Force kq | Out-Null
for ($i = 1; $i -le $luot; $i++) { foreach ($v in 'goc', 'moi') {
  $env:BENCH = $canh; $env:BENCH_FILE = "$PWD\film.mkv"; $env:BENCH_OUT = "$PWD\kq\$v.$i.json"; $env:BENCH_LOG = "$PWD\kq\$v.$i.txt"
  $p = Start-Process -PassThru -FilePath (Get-ChildItem "ra-$v\*.exe" | Select-Object -First 1).FullName -RedirectStandardOutput "kq\$v.$i.out" -RedirectStandardError "kq\$v.$i.err"
  if (-not $p.WaitForExit(600000)) { $p.Kill(); "het gio" }
  "== $v luot ${i}: thoat $($p.ExitCode)"; if (Test-Path $env:BENCH_LOG) { Get-Content $env:BENCH_LOG }
} }
