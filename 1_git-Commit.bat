<# : chooser
@echo off
chcp 65001 >nul
cd /d "%~dp0"
set "SCRIPT_DIR=%~dp0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$OutputEncoding = [System.Text.Encoding]::UTF8; [Console]::OutputEncoding = [System.Text.Encoding]::UTF8; [Console]::InputEncoding = [System.Text.Encoding]::UTF8; Get-Content -Encoding UTF8 '%~f0' | Out-String | Invoke-Expression"
exit /b
#>

# Function to reverse Persian text blocks so CMD displays them correctly (RTL hack)
function Format-RTL {
    param([string]$text)
    if ([string]::IsNullOrEmpty($text)) { return $text }
    
    $pattern = "[\u0600-\u06FF\u200C ]+"
    $evaluator = [System.Text.RegularExpressions.MatchEvaluator] {
        param($match)
        $str = $match.Value
        $chars = $str.ToCharArray()
        [Array]::Reverse($chars)
        return -join $chars
    }
    
    return [regex]::Replace($text, $pattern, $evaluator)
}

# Resolve script directory from environment variable passed by Batch wrapper
$scriptDir = $env:SCRIPT_DIR
if ($scriptDir -and $scriptDir.EndsWith("\")) {
    $scriptDir = $scriptDir.TrimEnd("\")
}
if ([string]::IsNullOrEmpty($scriptDir)) {
    $scriptDir = (Get-Item .).FullName
}
Set-Location -Path $scriptDir

# Check if git is installed
if (!(Get-Command git -ErrorAction SilentlyContinue)) {
    Write-Host "Error: Git is not installed. Please install Git first." -ForegroundColor Red
    Read-Host "Press Enter to exit..."
    exit 1
}

# Check if we are inside a git repository; offer to initialize if not
$isGit = git rev-parse --is-inside-work-tree 2>$null
if ($LastExitCode -ne 0 -or $isGit -ne "true") {
    Write-Host "This folder is not a git repository." -ForegroundColor Yellow
    $answer = Read-Host "Initialize a new git repository here? (y/n)"
    if ($answer -notmatch "^[Yy]") {
        Write-Host "Aborted." -ForegroundColor Red
        Read-Host "Press Enter to exit..."
        exit 1
    }
    git init
    if ($LastExitCode -ne 0) {
        Write-Host "Error: git init failed." -ForegroundColor Red
        Read-Host "Press Enter to exit..."
        exit 1
    }
    Write-Host "Git repository initialized successfully." -ForegroundColor Green
}

# Ensure Persian filenames are displayed correctly in git output
git config core.quotepath false
# Disable automatic LF<->CRLF conversion to avoid noisy warnings on Windows
git config core.autocrlf false

# Prompt to optionally push (default: exit on Enter; push only when '3' is entered)
function Invoke-OptionalPush {
    $choice = Read-Host "`nPress Enter to exit (or type 3 + Enter to git push)"
    if ($choice.Trim() -ne "3") { return }

    Write-Host "`nPushing to remote..." -ForegroundColor Cyan
    $upstream = git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>$null
    if ($LastExitCode -eq 0 -and -not [string]::IsNullOrWhiteSpace($upstream)) {
        git push
    } else {
        $branch = (git rev-parse --abbrev-ref HEAD 2>$null).Trim()
        if ([string]::IsNullOrWhiteSpace($branch) -or $branch -eq "HEAD") {
            Write-Host "Error: Cannot push detached HEAD without an upstream branch." -ForegroundColor Red
            Read-Host "`nPress Enter to exit..."
            return
        }
        git push -u origin $branch
    }

    if ($LastExitCode -eq 0) {
        Write-Host "`nSuccess: Pushed to remote." -ForegroundColor Green
    } else {
        Write-Host "`nError: git push failed." -ForegroundColor Red
    }
    Read-Host "`nPress Enter to exit..."
}

# Check for any changes
$env:LC_ALL = "C.UTF-8"
$status = git status --porcelain
if ([string]::IsNullOrWhiteSpace($status)) {
    Write-Host "No changes detected to commit." -ForegroundColor Yellow
    Invoke-OptionalPush
    exit 0
}

# Get current date
$dateStr = Get-Date -Format "yyyy-MM-dd"

# Find today's highest version number
$logPattern = "^${dateStr}_v"
$recentCommits = git log -n 50 --oneline
$highestVersion = 0

if ($recentCommits) {
    foreach ($commit in $recentCommits) {
        # The commit format is "hash message"
        $parts = $commit -split ' ', 2
        if ($parts.Length -gt 1) {
            $msg = $parts[1]
            if ($msg -match "^${dateStr}_v(\d+)") {
                $verNum = [int]$matches[1]
                if ($verNum -gt $highestVersion) {
                    $highestVersion = $verNum
                }
            }
        }
    }
}

# Calculate next version
$nextVersion = $highestVersion + 1
$commitMsg = "${dateStr}_v${nextVersion}"

Write-Host "========================================" -ForegroundColor Cyan
Write-Host "Preparing to commit changes..." -ForegroundColor Cyan
Write-Host "========================================" -ForegroundColor Cyan

# Display status of modified/added files
Write-Host "`nChanged Files:" -ForegroundColor Cyan
$statusLines = git status --short
if ($statusLines) {
    $statusLines | ForEach-Object { Write-Host (Format-RTL $_) }
}

# Ask user to confirm or edit commit message (pre-filled)
Write-Host "`nEdit commit name and press Enter:" -ForegroundColor Cyan
Add-Type -AssemblyName System.Windows.Forms
[System.Windows.Forms.SendKeys]::SendWait($commitMsg)
$userInput = Read-Host
if (-not [string]::IsNullOrWhiteSpace($userInput)) {
    $commitMsg = $userInput.Trim()
}

Write-Host "`nStaging all changes..." -ForegroundColor Cyan
$null = git add -A

Write-Host "Committing as '$commitMsg'..." -ForegroundColor Cyan
$null = git commit -m $commitMsg

if ($LastExitCode -eq 0) {
    Write-Host "`nSuccess: Committed as $commitMsg" -ForegroundColor Green
    Invoke-OptionalPush
} else {
    Write-Host "`nError: Failed to commit changes." -ForegroundColor Red
    Read-Host "`nPress Enter to exit..."
}
