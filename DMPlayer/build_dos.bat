@echo off
rem Build DMPLAY.COM from DMPLAY.ASM with NASM (https://www.nasm.us)
nasm -f bin -o DMPLAY.COM DMPLAY.ASM
if errorlevel 1 goto :eof
dir DMPLAY.COM
