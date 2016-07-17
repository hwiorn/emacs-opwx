#$ErrorActionPreference= 'silentlycontinue'
$ErrorActionPreference = 'stop'



function reg-get-app-path {
param ([string] $xxx)
$hklm_path = "Registry::HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\$xxx"
#TODO listing
$hklm_app_shell = "Registry::HKLM\SOFTWARE\Classes\Applications\$xxx\shell"
#TODO: try-catch
#(Get-ItemProperty  $hklm_path -Name "(default)")."(default)"
Push-Location
Set-Location Registry::
Get-ChildItem $hklm_app_shell | Select-Object -ExpandProperty name | ForEach-Object {
write-output ($_ -replace '^.+\\([^\\]+)$', '$1') (Get-ItemProperty -path "$_\command")."(default)"
}
Pop-Location
}
#reg-get-app-path "PotPlayer.exe"
#reg-get-app-path "notepad.exe"
#reg-get-app-path "wordpad.exe"

function reg-get-prog-path
{
## TODO: Windows.IsoFile -> Mount, Burn 
## TODO: DelegateExecute
# TODO: try-catch
param ([string] $progid)
$path = "Registry::HKCR\${progid}"
$shell_path = "$path\Shell\Open\Command"
$name =  (Get-ItemProperty -Path $path -Name "(default)")."(default)"
$cmd = (Get-ItemProperty -Path $shell_path -Name "(default)")."(default)"
write-output "$cmd"
}
#reg-get-prog-path "Bandizip.alz"
reg-get-prog-path "Windows.IsoFile"

function reg-list-app
{
param ([string] $drive,
       [string] $loc)
#Push-Location
#Set-Location "${drive}:\$loc"
$path = "Registry::$drive\$loc"
Get-Item $path |
Select-Object -ExpandProperty property |
ForEach-Object {
$assoc_path = "Registry::$drive\" +(Get-ItemProperty -Path "$path" -Name $_).$_ + "\FileAssociations"
Get-Item $assoc_path |
Select-Object -ExpandProperty property |
ForEach-Object {
# TODO : try catch
New-Object psobject -Property @{ "extension" = $_;
"value" = reg-get-prog-path (Get-ItemProperty -Path "$assoc_path" -Name $_).$_}
}# | Format-Table extension, value -AutoSize
} | Format-Table extension, value -AutoSize

#   Pop-Location
}

#reg-list-app "HKLM" "Software\RegisteredApplications"
#reg-list-app "HKCU" "Software\RegisteredApplications"

#TODO: Not Completed.
function reg-list-supported-type-of-apps {
Push-Location
Set-Location Registry::
Get-ChildItem HKEY_CLASSES_ROOT\\Applications | Select-Object -ExpandProperty Name | ForEach-Object {
$name = $_ -replace '^.+\\([^\\]+)$', '$1'
$type_path = "$_\SupportedTypes"
$sh_path = "$_\shell"
## Types
write-output $name
if (Test-Path $type_path) {
#write-output (Get-ItemProperty $type_path)
Get-ItemProperty $type_path | Select-Object -ExpandProperty Property | ForEach-Object {
write-output $_
}
}

## Shell
if (Test-Path $sh_path) {
#Get-ChildItem $sh_path | Select-Object -ExpandProperty name | ForEach-Object {
#write-output $name (Get-ItemProperty -path "$_\command")."(default)"
#}
}

}
Pop-Location
}
#reg-list-supported-type-of-apps

function reg-list-exts {
# TODO: shellex\ContextMenuHandler
Push-Location
Set-Location Registry::HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\FileExts
Get-ChildItem . | Select-Object -ExpandProperty Name | ForEach-Object {
$openwithlist_path = "$_\OpenWithList"
$openwithprogid_path = "$_\OpenWithProgIds"
if(Test-Path $openwithlist_path) {
write-output (Get-Item $openwithlist_path)
}
if(Test-Path $openwithprogid_path) {
write-output (Get-Item $openwithprogid_path)
}

}
Pop-Location
}
# reg-list-exts