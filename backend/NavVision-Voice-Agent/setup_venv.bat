@echo off
echo ============================================
echo  NavVision Agent – Windows Setup Script
echo ============================================

:: Require Python 3.10+
python --version 2>nul
if errorlevel 1 (
    echo ERROR: Python not found. Install Python 3.10+ from https://python.org
    pause & exit /b 1
)

:: Create virtual environment
echo.
echo [1/4] Creating virtual environment...
python -m venv .venv
if errorlevel 1 ( echo ERROR: venv creation failed. & pause & exit /b 1 )

:: Activate
echo [2/4] Activating environment...
call .venv\Scripts\activate.bat

:: Upgrade pip
echo [3/4] Upgrading pip...
python -m pip install --upgrade pip

:: Install dependencies
echo [4/4] Installing dependencies...
pip install -r requirements.txt
if errorlevel 1 ( echo ERROR: pip install failed. & pause & exit /b 1 )

:: Download Silero VAD model weights
echo.
echo [Extra] Downloading Silero VAD model...
python -c "from livekit.plugins import silero; silero.VAD.load()"

echo.
echo ============================================
echo  Setup complete!
echo.
echo  Next steps:
echo   1. Copy .env.example to .env and fill values
echo   2. Install Ollama: https://ollama.com
echo   3. Run:  ollama pull llama3.2:3b
echo   4. Start agent:  .venv\Scripts\activate ^& python agent.py dev
echo ============================================
pause
