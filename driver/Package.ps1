# Build with Windows PowerShell x64, MinGW-w64 UCRT and the built-in Windows Installer.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
[string]$build = Join-Path $root 'obj\VoltInstaller'
$dist = Join-Path $root 'dist'
[void](New-Item -ItemType Directory -Force -Path $build,$dist)
$dll = Join-Path $PSScriptRoot 'APVoltASIO.dll'
$msi = Join-Path $dist 'APVoltASIO-x64.msi'
$version = '1.0.0'
$name = 'AP Volt Float ASIO'
$clsid = '{B66BBE59-078E-4F67-8E6A-2094F698DAC3}'
$product = '{C33DC7BB-06A8-4375-B89D-53F1596DC7E4}'
$upgrade = '{34548BA0-82BA-4383-ACEC-15D85C89210B}'
$component = '{4083451F-446B-44D3-95E8-32C63EFCB91B}'

windres.exe -I $PSScriptRoot "$PSScriptRoot\portable.rc" -O coff -o "$build\portable.o"
if ($LASTEXITCODE) { throw 'Portable manifest compilation failed' }
g++.exe -std=c++20 -finput-charset=UTF-8 -Wall -Wextra -O2 -static -s -shared "$PSScriptRoot\asio.cpp" "$build\portable.o" -o $dll -lksuser -lksguid -lcfgmgr32 -lavrt -luuid
if ($LASTEXITCODE) { throw 'Driver compilation failed' }
$size = (Get-Item -LiteralPath $dll).Length
[string]$cab = Join-Path $build 'Volt.cab'
makecab.exe /D CompressionType=MSZIP $dll $cab | Out-Null
if ($LASTEXITCODE) { throw 'Cabinet creation failed' }

function Invoke-InstallerMethod($obj,[string]$method,[object[]]$arguments) {
    $obj.GetType().InvokeMember($method,'InvokeMethod',$null,$obj,$arguments)
}
function Get-InstallerValue($obj,[string]$property,[object[]]$arguments) {
    $obj.GetType().InvokeMember($property,'GetProperty',$null,$obj,$arguments)
}
function Add-InstallerTable([string]$name,[string]$columns,[string]$types,[string]$primary,[string[]]$rows) {
    $tab=[char]9
    $lines=@($columns,$types,"$name^$primary")+$rows
    $content=($lines -replace '\^',"$tab") -join [Environment]::NewLine
    [IO.File]::WriteAllText("$build\$name.idt",$content+[Environment]::NewLine,[Text.Encoding]::ASCII)
    Invoke-InstallerMethod $db Import @($build,"$name.idt")
}
$installer = New-Object -ComObject WindowsInstaller.Installer
[string]$temp = Join-Path $build 'APVoltASIO-x64.msi'
$db = Invoke-InstallerMethod $installer OpenDatabase @($temp,3)
$summary = Get-InstallerValue $db SummaryInformation @(20)
$metadata = @{ 1=1252; 2='Installation Database'; 3=$name; 4='AP Tool'; 7='x64;1033';
    9=[guid]::NewGuid().ToString('B').ToUpperInvariant(); 14=500; 15=2; 18='AP Tool'; 19=2 }
foreach ($p in $metadata.GetEnumerator()) {
    $summary.GetType().InvokeMember('Property','SetProperty',$null,$summary,@($p.Key,$p.Value))
}
Invoke-InstallerMethod $summary Persist @()
Add-InstallerTable Property 'Property^Value' 's72^l0' 'Property' @(
    "ProductCode^$product","UpgradeCode^$upgrade","ProductName^$name (x64)","ProductVersion^$version",
    'ProductLanguage^1033','Manufacturer^AP Tool','ALLUSERS^1','ARPNOMODIFY^1','INSTALLLEVEL^1',
    'ARPCOMMENTS^Float32 ASIO for USB 2010:002C. Uses the Windows USB Audio 2.0 driver.')
Add-InstallerTable Directory 'Directory^Directory_Parent^DefaultDir' 's72^S72^l255' 'Directory' @(
    'TARGETDIR^^SourceDir','ProgramFiles64Folder^TARGETDIR^.','VoltDir^ProgramFiles64Folder^APVOLT|AP Volt Float ASIO')
Add-InstallerTable Component 'Component^ComponentId^Directory_^Attributes^Condition^KeyPath' 's72^S38^s72^i2^S255^S72' 'Component' @(
    "VoltDriver^$component^VoltDir^256^^APVoltASIO.dll")
Add-InstallerTable Feature 'Feature^Feature_Parent^Title^Description^Display^Level^Directory_^Attributes' 's38^S38^L64^L255^I2^i2^S72^i2' 'Feature' @(
    'ASIO^^Volt Float32 ASIO^^1^1^^0')
Add-InstallerTable FeatureComponents 'Feature_^Component_' 's38^s72' 'Feature_^Component_' @('ASIO^VoltDriver')
Add-InstallerTable File 'File^Component_^FileName^FileSize^Version^Language^Attributes^Sequence' 's72^s72^l255^i4^S72^S20^I2^i4' 'File' @(
    "APVoltASIO.dll^VoltDriver^APVOLT.DLL|APVoltASIO.dll^$size^^^16384^1")
Add-InstallerTable Media 'DiskId^LastSequence^DiskPrompt^Cabinet^VolumeLabel^Source' 'i2^i4^L64^S255^S32^S72' 'DiskId' @('1^1^^#Volt.cab^^')
# MSI owns just this ASIO entry and its matching 64-bit COM class.
$com = "SOFTWARE\Classes\CLSID\$clsid"
$asio = "SOFTWARE\ASIO\$name"
Add-InstallerTable Registry 'Registry^Root^Key^Name^Value^Component_' 's72^i2^l255^L255^L0^s72' 'Registry' @(
    "ComName^2^$com^^$name^VoltDriver",
    "ComDLL^2^$com\InprocServer32^^[#APVoltASIO.dll]^VoltDriver",
    "ComThreading^2^$com\InprocServer32^ThreadingModel^Both^VoltDriver",
    "AsioId^2^$asio^CLSID^$clsid^VoltDriver",
    "AsioName^2^$asio^Description^$name^VoltDriver")
Add-InstallerTable InstallExecuteSequence 'Action^Condition^Sequence' 's72^S255^I2' 'Action' @(
    'CostInitialize^^800','FileCost^^900','CostFinalize^^1000','InstallValidate^^1400',
    'InstallInitialize^^1500','ProcessComponents^^1600','UnpublishFeatures^^1800',
    'RemoveRegistryValues^^2600','RemoveFiles^^3500','InstallFiles^^4000','WriteRegistryValues^^5000',
    'RegisterUser^^6000','RegisterProduct^^6100','PublishFeatures^^6300','PublishProduct^^6400','InstallFinalize^^6600')
$sql='INSERT INTO `_Streams` (`Name`, `Data`) VALUES (?, ?)'
$view = Invoke-InstallerMethod $db OpenView @($sql)
$record = Invoke-InstallerMethod $installer CreateRecord @(2)
$record.GetType().InvokeMember('StringData','SetProperty',$null,$record,@(1,'Volt.cab'))
Invoke-InstallerMethod $record SetStream @(2,$cab)
Invoke-InstallerMethod $view Execute @($record)
Invoke-InstallerMethod $view Close @()
Invoke-InstallerMethod $db Commit @()
foreach ($obj in @($record,$view,$summary,$db,$installer)) {
    [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($obj)
}
Copy-Item -LiteralPath $temp -Destination $msi -Force
Get-Item -LiteralPath $msi | Select-Object FullName,Length
