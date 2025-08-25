# Life CDP - Health Collateralized Debt Position 🏦💪

A DeFi-inspired health tracking system where sugar is debt and your health metrics are collateral. Track your Collateral Ratio (CR) to avoid "liquidation" by poor health choices.

## Features

- **Oura Ring Integration**: Real-time sync with Sleep, Readiness, Activity scores, and HRV
- **Collateral Ratio System**: Health metrics as collateral, sugar as debt
- **Risk Management**: Track your health position like a financial portfolio
- **Docker Deployment**: Easy containerized setup

## Quick Start

1. Clone the repository:
```bash
git clone https://github.com/Augurist/lifecdp.git
cd lifecdp

Create .env file with your Oura token:

bashOURA_TOKEN=your_oura_token_here
FLASK_SECRET_KEY=your_secret_key_here

Run with Docker:

bashdocker compose up -d

Access at http://localhost:8000

API Endpoints

GET / - Dashboard
POST /api/oracles/sync - Sync health data
GET /api/vault/status - Get current CR
POST /api/food/manual - Log food

Health Metrics

Collateral: Sleep Score, Readiness Score, Activity Score, HRV, Exercise
Risk/Debt: Sugar intake, Poor sleep, Low HRV

License
MIT
