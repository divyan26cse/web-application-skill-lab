@echo off
title AI Topic Explainer Server
echo Starting AI Topic Explainer...
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0server.ps1"
pause
