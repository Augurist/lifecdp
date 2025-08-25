#!/bin/bash
# create_lifecdp.sh - Creates all files for Life CDP project
# Run this script in your lifecdp directory to create all necessary files

echo "Creating Life CDP files..."

# Create directories
mkdir -p templates static instance

# ============================================================================
# Create app.py - The main Flask application
# ============================================================================

cat > app.py << 'EOF'
#!/usr/bin/env python3
"""
Life CDP - Collateralized Debt Position for Health
A DeFi-inspired health tracking system where sugar equals liquidation risk
"""

from flask import Flask, render_template, jsonify, request, send_from_directory
from flask_sqlalchemy import SQLAlchemy
from flask_cors import CORS
from datetime import datetime, timedelta
import os
import json
import requests
from typing import Dict, List, Optional
import hashlib
import time

# Initialize Flask app
app = Flask(__name__, static_folder='static', template_folder='templates')
app.config['SECRET_KEY'] = os.environ.get('SECRET_KEY', 'vault-life-cdp-secret-2025')
app.config['SQLALCHEMY_DATABASE_URI'] = 'sqlite:///vault.db'
app.config['SQLALCHEMY_TRACK_MODIFICATIONS'] = False

# Initialize extensions
db = SQLAlchemy(app)
CORS(app)

# ============================================================================
# DATABASE MODELS
# ============================================================================

class VaultState(db.Model):
    """Main vault state tracking"""
    id = db.Column(db.Integer, primary_key=True)
    timestamp = db.Column(db.DateTime, default=datetime.utcnow)
    collateral_ratio = db.Column(db.Float, default=1.20)
    collateral_total = db.Column(db.Float, default=0)
    risk_total = db.Column(db.Float, default=0)
    years_of_life = db.Column(db.Float, default=47)
    streak_days = db.Column(db.Integer, default=0)
    status = db.Column(db.String(20), default='SAFE')
    
class LedgerEntry(db.Model):
    """Transaction ledger for all health events"""
    id = db.Column(db.Integer, primary_key=True)
    timestamp = db.Column(db.DateTime, default=datetime.utcnow)
    entry_type = db.Column(db.String(20))  # 'collateral' or 'risk'
    description = db.Column(db.String(200))
    impact = db.Column(db.Float)
    source = db.Column(db.String(50))  # 'manual', 'mfp', 'oura', 'withings'
    
class OracleStatus(db.Model):
    """Track oracle (API) connectivity"""
    id = db.Column(db.Integer, primary_key=True)
    oracle_name = db.Column(db.String(50), unique=True)
    last_sync = db.Column(db.DateTime)
    is_online = db.Column(db.Boolean, default=False)
    last_error = db.Column(db.String(200))
    
class DailyMetrics(db.Model):
    """Daily aggregated metrics"""
    id = db.Column(db.Integer, primary_key=True)
    date = db.Column(db.Date, unique=True)
    sugar_grams = db.Column(db.Float, default=0)
    protein_grams = db.Column(db.Float, default=0)
    fiber_grams = db.Column(db.Float, default=0)
    exercise_minutes = db.Column(db.Integer, default=0)
    sleep_hours = db.Column(db.Float, default=0)
    hrv = db.Column(db.Float)
    rhr = db.Column(db.Float)
    weight = db.Column(db.Float)
    collateral_earned = db.Column(db.Float, default=0)
    risk_incurred = db.Column(db.Float, default=0)
    final_cr = db.Column(db.Float)

# ============================================================================
# COLLATERAL RATIO CALCULATOR
# ============================================================================

class VaultCalculator:
    """Core logic for calculating collateral ratios and health metrics"""
    
    # Weight factors for different inputs
    WEIGHTS = {
        'sugar_per_gram': -0.15,  # Heavy penalty
        'protein_per_gram': 0.02,
        'fiber_per_gram': 0.03,
        'exercise_zone2_min': 0.05,
        'exercise_intense_min': 0.08,
        'sleep_hour': 0.10,
        'hrv_above_baseline': 0.02,
        'clean_day_bonus': 2.0,
        'fasting_hour': 0.05
    }
    
    # Thresholds
    SUGAR_DAILY_MAX = 25  # grams
    PROTEIN_TARGET = 100  # grams
    FIBER_TARGET = 30  # grams
    SLEEP_TARGET = 8  # hours
    
    @classmethod
    def calculate_cr(cls, metrics: Dict) -> Dict:
        """Calculate collateral ratio from daily metrics"""
        collateral = 10.0  # Base collateral
        risk = 8.0  # Base risk
        
        # Process positive factors (collateral)
        if metrics.get('protein_grams', 0) >= cls.PROTEIN_TARGET:
            collateral += cls.WEIGHTS['protein_per_gram'] * metrics['protein_grams']
        
        if metrics.get('fiber_grams', 0) >= cls.FIBER_TARGET:
            collateral += cls.WEIGHTS['fiber_per_gram'] * metrics['fiber_grams']
            
        collateral += cls.WEIGHTS['exercise_zone2_min'] * metrics.get('zone2_minutes', 0)
        collateral += cls.WEIGHTS['exercise_intense_min'] * metrics.get('intense_minutes', 0)
        collateral += cls.WEIGHTS['sleep_hour'] * min(metrics.get('sleep_hours', 0), 9)
        
        # Clean day bonus
        if metrics.get('sugar_grams', 0) <= 5:
            collateral += cls.WEIGHTS['clean_day_bonus']
        
        # Process negative factors (risk)
        sugar_excess = max(0, metrics.get('sugar_grams', 0) - cls.SUGAR_DAILY_MAX)
        risk += abs(cls.WEIGHTS['sugar_per_gram']) * sugar_excess * 2  # Double penalty for excess
        
        # Sleep debt
        sleep_debt = max(0, cls.SLEEP_TARGET - metrics.get('sleep_hours', 0))
        risk += sleep_debt * 0.5
        
        # Calculate ratio
        cr = collateral / risk if risk > 0 else 2.0
        
        # Determine status
        if cr >= 1.20:
            status = 'SAFE'
        elif cr >= 1.05:
            status = 'WATCH'
        elif cr >= 1.00:
            status = 'MARGIN_CALL'
        else:
            status = 'LIQUIDATED'
            
        return {
            'collateral': round(collateral, 2),
            'risk': round(risk, 2),
            'ratio': round(cr, 2),
            'status': status,
            'sugar_remaining': max(0, cls.SUGAR_DAILY_MAX - metrics.get('sugar_grams', 0))
        }

# ============================================================================
# API INTEGRATIONS
# ============================================================================

class HealthOracles:
    """Integration with health tracking APIs"""
    
    @staticmethod
    def sync_myfitnesspal(username: str = None) -> Dict:
        """Sync with MyFitnessPal API (mock implementation)"""
        # In production, use myfitnesspal Python package
        # For now, return mock data
        return {
            'success': True,
            'data': {
                'sugar_grams': 18,
                'protein_grams': 85,
                'fiber_grams': 22,
                'calories': 1850,
                'last_meal_time': datetime.now() - timedelta(hours=2)
            }
        }
    
    @staticmethod
    def sync_oura(token: str = None) -> Dict:
        """Sync with Oura Ring API"""
        # Mock implementation - replace with actual Oura API
        return {
            'success': True,
            'data': {
                'sleep_hours': 7.5,
                'hrv': 45,
                'rhr': 58,
                'activity_minutes': 65,
                'readiness_score': 82
            }
        }
    
    @staticmethod
    def sync_withings(token: str = None) -> Dict:
        """Sync with Withings Scale API"""
        # Mock implementation - replace with actual Withings API
        return {
            'success': True,
            'data': {
                'weight': 175.5,
                'body_fat': 18.5,
                'muscle_mass': 142.8
            }
        }

# ============================================================================
# TWITTER INTEGRATION
# ============================================================================

class SocialAccountability:
    """Post to Twitter when CR drops below threshold"""
    
    @staticmethod
    def post_margin_call(cr: float) -> bool:
        """Post margin call warning to Twitter"""
        # In production, use tweepy for Twitter API
        message = f"⚠️ MARGIN CALL: Health CDP at {cr:.2f} CR. Sugar is liquidation. #LifeCDP"
        # Mock implementation
        print(f"Would post to Twitter: {message}")
        return True

# ============================================================================
# API ROUTES
# ============================================================================

@app.route('/')
def index():
    """Serve the main dashboard"""
    return render_template('index.html')

@app.route('/api/vault/status', methods=['GET'])
def get_vault_status():
    """Get current vault status"""
    vault = VaultState.query.order_by(VaultState.timestamp.desc()).first()
    
    if not vault:
        # Initialize vault
        vault = VaultState(
            collateral_ratio=1.20,
            years_of_life=47,
            status='SAFE'
        )
        db.session.add(vault)
        db.session.commit()
    
    # Get today's metrics
    today = datetime.now().date()
    metrics = DailyMetrics.query.filter_by(date=today).first()
    
    return jsonify({
        'collateral_ratio': vault.collateral_ratio,
        'collateral_total': vault.collateral_total,
        'risk_total': vault.risk_total,
        'years_of_life': vault.years_of_life,
        'streak_days': vault.streak_days,
        'status': vault.status,
        'sugar_remaining': metrics.sugar_grams if metrics else 25,
        'timestamp': vault.timestamp.isoformat()
    })

@app.route('/api/ledger', methods=['GET'])
def get_ledger():
    """Get recent ledger entries"""
    limit = request.args.get('limit', 20, type=int)
    entries = LedgerEntry.query.order_by(LedgerEntry.timestamp.desc()).limit(limit).all()
    
    return jsonify([{
        'id': e.id,
        'timestamp': e.timestamp.isoformat(),
        'type': e.entry_type,
        'description': e.description,
        'impact': e.impact,
        'source': e.source
    } for e in entries])

@app.route('/api/ledger', methods=['POST'])
def add_ledger_entry():
    """Add a new ledger entry"""
    data = request.json
    
    entry = LedgerEntry(
        entry_type=data.get('type', 'collateral'),
        description=data.get('description'),
        impact=data.get('impact', 0),
        source=data.get('source', 'manual')
    )
    db.session.add(entry)
    
    # Update vault state
    vault = VaultState.query.order_by(VaultState.timestamp.desc()).first()
    if entry.entry_type == 'collateral':
        vault.collateral_total += entry.impact
    else:
        vault.risk_total += abs(entry.impact)
    
    # Recalculate CR
    vault.collateral_ratio = vault.collateral_total / vault.risk_total if vault.risk_total > 0 else 2.0
    
    # Check for margin call
    if vault.collateral_ratio < 1.05 and vault.status != 'MARGIN_CALL':
        SocialAccountability.post_margin_call(vault.collateral_ratio)
        vault.status = 'MARGIN_CALL'
    
    db.session.commit()
    
    return jsonify({'success': True, 'id': entry.id})

@app.route('/api/actions/<action>', methods=['POST'])
def log_action(action):
    """Log a health action"""
    actions = {
        'burn_craving': {'description': 'Craving burned: 90 seconds', 'impact': 0.5},
        'burpees': {'description': '90-Second Burpee Burst', 'impact': 0.8},
        'squats': {'description': '30 Squats + 1-min Plank', 'impact': 0.6},
        'walk': {'description': 'Walk the Block: 8 minutes', 'impact': 0.4},
        'protein': {'description': '30g Protein logged', 'impact': 0.5},
        'fiber': {'description': 'Fiber boost logged', 'impact': 0.3},
        'cold': {'description': 'Cold shower: 2 minutes', 'impact': 0.4},
        'hold_line': {'description': 'HOLD THE LINE', 'impact': 0.1}
    }
    
    if action not in actions:
        return jsonify({'error': 'Invalid action'}), 400
    
    action_data = actions[action]
    entry = LedgerEntry(
        entry_type='collateral',
        description=f"{action_data['description']} → +Collateral",
        impact=action_data['impact'],
        source='manual'
    )
    db.session.add(entry)
    
    # Update vault
    vault = VaultState.query.order_by(VaultState.timestamp.desc()).first()
    vault.collateral_total += action_data['impact']
    vault.collateral_ratio = vault.collateral_total / vault.risk_total if vault.risk_total > 0 else 2.0
    
    db.session.commit()
    
    return jsonify({'success': True, 'impact': action_data['impact']})

@app.route('/api/oracles/sync', methods=['POST'])
def sync_oracles():
    """Sync all health data oracles"""
    results = {}
    
    # Sync MyFitnessPal
    mfp_data = HealthOracles.sync_myfitnesspal()
    if mfp_data['success']:
        oracle = OracleStatus.query.filter_by(oracle_name='MyFitnessPal').first()
        if not oracle:
            oracle = OracleStatus(oracle_name='MyFitnessPal')
        oracle.last_sync = datetime.now()
        oracle.is_online = True
        db.session.add(oracle)
        results['myfitnesspal'] = mfp_data['data']
    
    # Sync Oura
    oura_data = HealthOracles.sync_oura()
    if oura_data['success']:
        oracle = OracleStatus.query.filter_by(oracle_name='Oura').first()
        if not oracle:
            oracle = OracleStatus(oracle_name='Oura')
        oracle.last_sync = datetime.now()
        oracle.is_online = True
        db.session.add(oracle)
        results['oura'] = oura_data['data']
    
    # Sync Withings
    withings_data = HealthOracles.sync_withings()
    if withings_data['success']:
        oracle = OracleStatus.query.filter_by(oracle_name='Withings').first()
        if not oracle:
            oracle = OracleStatus(oracle_name='Withings')
        oracle.last_sync = datetime.now()
        oracle.is_online = True
        db.session.add(oracle)
        results['withings'] = withings_data['data']
    
    # Update daily metrics
    today = datetime.now().date()
    metrics = DailyMetrics.query.filter_by(date=today).first()
    if not metrics:
        metrics = DailyMetrics(date=today)
    
    # Update from synced data
    if 'myfitnesspal' in results:
        metrics.sugar_grams = results['myfitnesspal']['sugar_grams']
        metrics.protein_grams = results['myfitnesspal']['protein_grams']
        metrics.fiber_grams = results['myfitnesspal']['fiber_grams']
    
    if 'oura' in results:
        metrics.sleep_hours = results['oura']['sleep_hours']
        metrics.hrv = results['oura']['hrv']
        metrics.rhr = results['oura']['rhr']
    
    if 'withings' in results:
        metrics.weight = results['withings']['weight']
    
    # Calculate new CR
    calc_result = VaultCalculator.calculate_cr({
        'sugar_grams': metrics.sugar_grams,
        'protein_grams': metrics.protein_grams,
        'fiber_grams': metrics.fiber_grams,
        'sleep_hours': metrics.sleep_hours,
        'zone2_minutes': 30,  # Mock data
        'intense_minutes': 15  # Mock data
    })
    
    metrics.collateral_earned = calc_result['collateral']
    metrics.risk_incurred = calc_result['risk']
    metrics.final_cr = calc_result['ratio']
    
    db.session.add(metrics)
    
    # Update vault state
    vault = VaultState.query.order_by(VaultState.timestamp.desc()).first()
    vault.collateral_ratio = calc_result['ratio']
    vault.status = calc_result['status']
    
    db.session.commit()
    
    return jsonify({
        'success': True,
        'data': results,
        'cr': calc_result
    })

@app.route('/api/oracles/status', methods=['GET'])
def get_oracle_status():
    """Get status of all oracles"""
    oracles = OracleStatus.query.all()
    
    # Check for missing data penalties
    penalties = []
    now = datetime.now()
    
    for oracle in oracles:
        if oracle.last_sync:
            hours_since = (now - oracle.last_sync).total_seconds() / 3600
            
            if oracle.oracle_name == 'MyFitnessPal' and hours_since > 24:
                penalties.append({'oracle': 'MyFitnessPal', 'penalty': 'Risk +2.0'})
            elif oracle.oracle_name == 'Oura' and hours_since > 48:
                penalties.append({'oracle': 'Oura', 'penalty': 'Risk +1.0'})
            elif oracle.oracle_name == 'Withings' and hours_since > 72:
                penalties.append({'oracle': 'Withings', 'penalty': 'Risk +0.5'})
    
    return jsonify({
        'oracles': [{
            'name': o.oracle_name,
            'is_online': o.is_online,
            'last_sync': o.last_sync.isoformat() if o.last_sync else None
        } for o in oracles],
        'penalties': penalties
    })

@app.route('/api/liquidation/check', methods=['GET'])
def check_liquidation():
    """Check liquidation conditions"""
    vault = VaultState.query.order_by(VaultState.timestamp.desc()).first()
    
    # Get 3-day average CR
    three_days_ago = datetime.now() - timedelta(days=3)
    recent_metrics = DailyMetrics.query.filter(
        DailyMetrics.date >= three_days_ago.date()
    ).all()
    
    if recent_metrics:
        avg_cr = sum(m.final_cr for m in recent_metrics if m.final_cr) / len(recent_metrics)
    else:
        avg_cr = vault.collateral_ratio
    
    liquidation_conditions = {
        'current_cr': vault.collateral_ratio,
        'three_day_avg_cr': avg_cr,
        'is_liquidated': avg_cr < 1.00,
        'margin_call': 1.00 <= avg_cr < 1.05,
        'warning': 1.05 <= avg_cr < 1.20
    }
    
    if liquidation_conditions['is_liquidated']:
        # Trigger liquidation protocol
        vault.status = 'LIQUIDATED'
        vault.streak_days = 0
        db.session.commit()
        
        # Post to Twitter
        SocialAccountability.post_margin_call(avg_cr)
    
    return jsonify(liquidation_conditions)

@app.route('/api/reset', methods=['POST'])
def reset_vault():
    """Reset vault after liquidation (72-hour protocol)"""
    data = request.json
    
    if data.get('confirm') != 'RESET_VAULT':
        return jsonify({'error': 'Confirmation required'}), 400
    
    # Create new vault state
    vault = VaultState(
        collateral_ratio=1.00,
        collateral_total=10.0,
        risk_total=10.0,
        years_of_life=47,
        streak_days=0,
        status='REBUILDING'
    )
    db.session.add(vault)
    
    # Add reset entry to ledger
    entry = LedgerEntry(
        entry_type='collateral',
        description='Vault Reset: Beginning 72-hour rebuild protocol',
        impact=0,
        source='system'
    )
    db.session.add(entry)
    db.session.commit()
    
    return jsonify({'success': True, 'message': '72-hour rebuild protocol initiated'})

# ============================================================================
# STATIC FILES
# ============================================================================

@app.route('/static/<path:path>')
def send_static(path):
    return send_from_directory('static', path)

# ============================================================================
# DATABASE INITIALIZATION
# ============================================================================

def init_database():
    """Initialize database with default values"""
    with app.app_context():
        db.create_all()
        
        # Check if vault exists
        vault = VaultState.query.first()
        if not vault:
            vault = VaultState(
                collateral_ratio=1.20,
                collateral_total=12.0,
                risk_total=10.0,
                years_of_life=47,
                streak_days=0,
                status='SAFE'
            )
            db.session.add(vault)
            
            # Add initial ledger entry
            entry = LedgerEntry(
                entry_type='collateral',
                description='Vault initialized',
                impact=0,
                source='system'
            )
            db.session.add(entry)
            
            # Initialize oracle status
            for oracle_name in ['MyFitnessPal', 'Oura', 'Withings']:
                oracle = OracleStatus(
                    oracle_name=oracle_name,
                    is_online=False
                )
                db.session.add(oracle)
            
            db.session.commit()
            print("✅ Database initialized")

# ============================================================================
# MAIN
# ============================================================================

if __name__ == '__main__':
    init_database()
    port = int(os.environ.get('PORT', 6000))
    app.run(host='0.0.0.0', port=port, debug=True)
EOF

echo "✅ Created app.py"

# ============================================================================
# Create templates/index.html - The dashboard
# ============================================================================

cat > templates/index.html << 'EOF'
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <meta name="viewport" content="width=device-width, initial-scale=1.0">
    <title>VAULT - Life CDP</title>
    <style>
        * {
            margin: 0;
            padding: 0;
            box-sizing: border-box;
        }

        :root {
            --bg-primary: #0a0a0a;
            --bg-secondary: #141414;
            --bg-tertiary: #1a1a1a;
            --text-primary: #ffffff;
            --text-secondary: #888888;
            --accent-safe: #00ff88;
            --accent-warning: #ffaa00;
            --accent-danger: #ff3366;
            --accent-liquidation: #ff0044;
            --border: #2a2a2a;
            --ether: #627eea;
        }

        body {
            font-family: 'SF Mono', 'Monaco', 'Inconsolata', monospace;
            background: var(--bg-primary);
            color: var(--text-primary);
            min-height: 100vh;
            overflow-x: hidden;
        }

        .container {
            max-width: 1400px;
            margin: 0 auto;
            padding: 20px;
        }

        /* Header */
        .header {
            display: flex;
            justify-content: space-between;
            align-items: center;
            padding: 20px 0;
            border-bottom: 1px solid var(--border);
            margin-bottom: 30px;
        }

        .logo {
            font-size: 24px;
            font-weight: bold;
            letter-spacing: 4px;
            background: linear-gradient(90deg, var(--accent-safe), var(--ether));
            -webkit-background-clip: text;
            -webkit-text-fill-color: transparent;
        }

        .vault-value {
            text-align: right;
        }

        .vault-label {
            color: var(--text-secondary);
            font-size: 12px;
            text-transform: uppercase;
            letter-spacing: 1px;
        }

        .vault-years {
            font-size: 24px;
            margin-top: 5px;
        }

        .arrow {
            color: var(--accent-safe);
            margin: 0 10px;
        }

        /* Main CR Display */
        .cr-display {
            background: var(--bg-secondary);
            border-radius: 20px;
            padding: 40px;
            text-align: center;
            margin-bottom: 30px;
            position: relative;
            overflow: hidden;
        }

        .cr-display::before {
            content: '';
            position: absolute;
            top: 0;
            left: 0;
            right: 0;
            height: 4px;
            background: var(--accent-safe);
            transition: all 0.3s ease;
        }

        .cr-display.warning::before {
            background: var(--accent-warning);
        }

        .cr-display.danger::before {
            background: var(--accent-danger);
        }

        .cr-display.liquidation::before {
            background: var(--accent-liquidation);
            animation: pulse 1s infinite;
        }

        @keyframes pulse {
            0%, 100% { opacity: 1; }
            50% { opacity: 0.5; }
        }

        .cr-label {
            color: var(--text-secondary);
            font-size: 14px;
            text-transform: uppercase;
            letter-spacing: 2px;
            margin-bottom: 10px;
        }

        .cr-value {
            font-size: 72px;
            font-weight: bold;
            line-height: 1;
            margin-bottom: 10px;
        }

        .cr-status {
            font-size: 18px;
            text-transform: uppercase;
            letter-spacing: 2px;
            padding: 8px 20px;
            border-radius: 20px;
            display: inline-block;
            margin-top: 10px;
        }

        .status-safe {
            background: rgba(0, 255, 136, 0.1);
            color: var(--accent-safe);
        }

        .status-watch {
            background: rgba(255, 170, 0, 0.1);
            color: var(--accent-warning);
        }

        .status-margin {
            background: rgba(255, 51, 102, 0.1);
            color: var(--accent-danger);
        }

        .status-liquidated {
            background: rgba(255, 0, 68, 0.1);
            color: var(--accent-liquidation);
        }

        /* Metrics Grid */
        .metrics-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(250px, 1fr));
            gap: 20px;
            margin-bottom: 30px;
        }

        .metric-card {
            background: var(--bg-secondary);
            border-radius: 12px;
            padding: 20px;
            border: 1px solid var(--border);
            transition: all 0.3s ease;
        }

        .metric-card:hover {
            border-color: var(--accent-safe);
            transform: translateY(-2px);
        }

        .metric-header {
            display: flex;
            justify-content: space-between;
            align-items: center;
            margin-bottom: 15px;
        }

        .metric-title {
            color: var(--text-secondary);
            font-size: 12px;
            text-transform: uppercase;
            letter-spacing: 1px;
        }

        .metric-icon {
            width: 24px;
            height: 24px;
            border-radius: 50%;
            display: flex;
            align-items: center;
            justify-content: center;
        }

        .metric-value {
            font-size: 28px;
            font-weight: bold;
            margin-bottom: 5px;
        }

        .metric-change {
            font-size: 14px;
            color: var(--text-secondary);
        }

        .positive {
            color: var(--accent-safe);
        }

        .negative {
            color: var(--accent-danger);
        }

        /* Action Buttons */
        .action-section {
            background: var(--bg-secondary);
            border-radius: 12px;
            padding: 30px;
            margin-bottom: 30px;
        }

        .action-title {
            font-size: 18px;
            margin-bottom: 20px;
            text-transform: uppercase;
            letter-spacing: 2px;
        }

        .action-grid {
            display: grid;
            grid-template-columns: repeat(auto-fit, minmax(200px, 1fr));
            gap: 15px;
        }

        .action-btn {
            background: var(--bg-tertiary);
            border: 2px solid var(--border);
            color: var(--text-primary);
            padding: 15px 20px;
            border-radius: 10px;
            cursor: pointer;
            transition: all 0.3s ease;
            font-family: inherit;
            font-size: 14px;
            text-transform: uppercase;
            letter-spacing: 1px;
            position: relative;
            overflow: hidden;
        }

        .action-btn:hover {
            border-color: var(--accent-safe);
            transform: translateY(-2px);
        }

        .action-btn.primary {
            background: linear-gradient(135deg, var(--accent-safe), var(--ether));
            border: none;
            font-weight: bold;
            font-size: 16px;
        }

        .action-btn.danger {
            border-color: var(--accent-danger);
        }

        .action-btn.danger:hover {
            background: rgba(255, 51, 102, 0.1);
        }

        /* Ledger Feed */
        .ledger {
            background: var(--bg-secondary);
            border-radius: 12px;
            padding: 30px;
            max-height: 400px;
            overflow-y: auto;
        }

        .ledger-title {
            font-size: 18px;
            margin-bottom: 20px;
            text-transform: uppercase;
            letter-spacing: 2px;
        }

        .ledger-entry {
            padding: 12px;
            margin-bottom: 10px;
            background: var(--bg-tertiary);
            border-radius: 8px;
            display: flex;
            justify-content: space-between;
            align-items: center;
            border-left: 3px solid transparent;
            transition: all 0.3s ease;
        }

        .ledger-entry.collateral {
            border-left-color: var(--accent-safe);
        }

        .ledger-entry.risk {
            border-left-color: var(--accent-danger);
        }

        .ledger-time {
            color: var(--text-secondary);
            font-size: 12px;
        }

        .ledger-text {
            flex: 1;
            margin: 0 15px;
        }

        .ledger-impact {
            font-weight: bold;
        }

        /* Oracle Status */
        .oracle-status {
            position: fixed;
            bottom: 20px;
            right: 20px;
            background: var(--bg-secondary);
            border-radius: 12px;
            padding: 15px;
            border: 1px solid var(--border);
            width: 300px;
        }

        .oracle-title {
            font-size: 12px;
            text-transform: uppercase;
            letter-spacing: 1px;
            color: var(--text-secondary);
            margin-bottom: 15px;
        }

        .oracle-item {
            display: flex;
            justify-content: space-between;
            align-items: center;
            margin-bottom: 10px;
        }

        .oracle-name {
            font-size: 14px;
        }

        .oracle-indicator {
            width: 8px;
            height: 8px;
            border-radius: 50%;
            background: var(--accent-safe);
        }

        .oracle-indicator.offline {
            background: var(--accent-danger);
            animation: blink 1s infinite;
        }

        @keyframes blink {
            0%, 100% { opacity: 1; }
            50% { opacity: 0.3; }
        }

        /* Identity Anchors */
        .identity-anchors {
            text-align: center;
            padding: 40px 0;
            font-size: 20px;
            letter-spacing: 3px;
            text-transform: uppercase;
            opacity: 0.7;
        }

        .anchor {
            margin: 10px 0;
        }

        /* Scrollbar */
        ::-webkit-scrollbar {
            width: 8px;
        }

        ::-webkit-scrollbar-track {
            background: var(--bg-tertiary);
        }

        ::-webkit-scrollbar-thumb {
            background: var(--border);
            border-radius: 4px;
        }

        ::-webkit-scrollbar-thumb:hover {
            background: var(--text-secondary);
        }

        /* Modal */
        .modal {
            display: none;
            position: fixed;
            top: 0;
            left: 0;
            right: 0;
            bottom: 0;
            background: rgba(0, 0, 0, 0.9);
            z-index: 1000;
            align-items: center;
            justify-content: center;
        }

        .modal.active {
            display: flex;
        }

        .modal-content {
            background: var(--bg-secondary);
            border-radius: 20px;
            padding: 40px;
            max-width: 500px;
            width: 90%;
            text-align: center;
        }

        .modal-title {
            font-size: 24px;
            margin-bottom: 20px;
            text-transform: uppercase;
            letter-spacing: 2px;
        }

        .timer-display {
            font-size: 72px;
            font-weight: bold;
            margin: 30px 0;
            color: var(--accent-safe);
        }

        .modal-btn {
            background: linear-gradient(135deg, var(--accent-safe), var(--ether));
            border: none;
            color: var(--text-primary);
            padding: 15px 40px;
            border-radius: 10px;
            cursor: pointer;
            font-size: 16px;
            font-weight: bold;
            text-transform: uppercase;
            letter-spacing: 2px;
            margin: 10px;
        }
    </style>
</head>
<body>
    <div class="container">
        <!-- Header -->
        <div class="header">
            <div class="logo">VAULT</div>
            <div class="vault-value">
                <div class="vault-label">Vault Value</div>
                <div class="vault-years">
                    <span id="currentYears">47</span>
                    <span class="arrow">→</span>
                    <span style="color: var(--accent-safe)">1,000</span>
                </div>
            </div>
        </div>

        <!-- Main CR Display -->
        <div class="cr-display" id="crDisplay">
            <div class="cr-label">Collateral Ratio</div>
            <div class="cr-value" id="crValue">1.23</div>
            <div class="cr-status status-safe" id="crStatus">SAFE</div>
        </div>

        <!-- Metrics Grid -->
        <div class="metrics-grid">
            <div class="metric-card">
                <div class="metric-header">
                    <div class="metric-title">Sugar Liquidation</div>
                    <div class="metric-icon" style="background: rgba(255, 51, 102, 0.2);">🍬</div>
                </div>
                <div class="metric-value"><span id="sugarRemaining">42</span>g</div>
                <div class="metric-change">Remaining today before margin call</div>
            </div>

            <div class="metric-card">
                <div class="metric-header">
                    <div class="metric-title">Collateral</div>
                    <div class="metric-icon" style="background: rgba(0, 255, 136, 0.2);">💪</div>
                </div>
                <div class="metric-value">+<span id="collateralToday">7.5</span></div>
                <div class="metric-change positive">↑ 12% from yesterday</div>
            </div>

            <div class="metric-card">
                <div class="metric-header">
                    <div class="metric-title">Risk</div>
                    <div class="metric-icon" style="background: rgba(255, 170, 0, 0.2);">⚠️</div>
                </div>
                <div class="metric-value"><span id="riskToday">3.0</span></div>
                <div class="metric-change negative">↑ 5% from yesterday</div>
            </div>

            <div class="metric-card">
                <div class="metric-header">
                    <div class="metric-title">Streak</div>
                    <div class="metric-icon" style="background: rgba(98, 126, 234, 0.2);">🔥</div>
                </div>
                <div class="metric-value"><span id="streak">4</span> days</div>
                <div class="metric-change">Clean sugar days</div>
            </div>
        </div>

        <!-- Action Buttons -->
        <div class="action-section">
            <div class="action-title">Actions</div>
            <div class="action-grid">
                <button class="action-btn primary" onclick="burnCraving()">
                    BURN THE CRAVING
                </button>
                <button class="action-btn" onclick="logAction('burpees')">
                    90-Second Burpee Burst
                </button>
                <button class="action-btn" onclick="logAction('squats')">
                    30 Slow Squats + Plank
                </button>
                <button class="action-btn" onclick="logAction('walk')">
                    Walk the Block (8 min)
                </button>
                <button class="action-btn" onclick="logAction('protein')">
                    30g Protein Fix
                </button>
                <button class="action-btn" onclick="logAction('fiber')">
                    Fiber Boost
                </button>
                <button class="action-btn" onclick="logAction('cold')">
                    Cold Shower (2 min)
                </button>
                <button class="action-btn danger" onclick="holdLine()">
                    HOLD THE LINE
                </button>
            </div>
        </div>

        <!-- Ledger Feed -->
        <div class="ledger">
            <div class="ledger-title">Ledger</div>
            <div id="ledgerFeed">
                <div class="ledger-entry collateral">
                    <span class="ledger-time">14:32</span>
                    <span class="ledger-text">+25 min Zone 2 → +Collateral</span>
                    <span class="ledger-impact positive">+2.5</span>
                </div>
                <div class="ledger-entry collateral">
                    <span class="ledger-time">12:15</span>
                    <span class="ledger-text">Breakfast: +28g protein, +9g fiber → +Collateral</span>
                    <span class="ledger-impact positive">+3.7</span>
                </div>
                <div class="ledger-entry risk">
                    <span class="ledger-time">10:30</span>
                    <span class="ledger-text">Snack: +18g added sugar → +Risk</span>
                    <span class="ledger-impact negative">-2.4</span>
                </div>
                <div class="ledger-entry collateral">
                    <span class="ledger-time">07:00</span>
                    <span class="ledger-text">Sleep: 7.5 hours, HRV 45 → +Collateral</span>
                    <span class="ledger-impact positive">+1.8</span>
                </div>
            </div>
        </div>

        <!-- Identity Anchors -->
        <div class="identity-anchors">
            <div class="anchor">Sugar is liquidation</div>
            <div class="anchor" style="color: var(--ether)">Ether compounds. So do I.</div>
        </div>
    </div>

    <!-- Oracle Status -->
    <div class="oracle-status">
        <div class="oracle-title">Oracle Status</div>
        <div class="oracle-item">
            <span class="oracle-name">MyFitnessPal</span>
            <div class="oracle-indicator" id="mfpStatus"></div>
        </div>
        <div class="oracle-item">
            <span class="oracle-name">Oura Ring</span>
            <div class="oracle-indicator" id="ouraStatus"></div>
        </div>
        <div class="oracle-item">
            <span class="oracle-name">Withings Scale</span>
            <div class="oracle-indicator" id="withingsStatus"></div>
        </div>
    </div>

    <!-- Burn Craving Modal -->
    <div class="modal" id="burnModal">
        <div class="modal-content">
            <div class="modal-title">BURN THE CRAVING</div>
            <div class="timer-display" id="timer">90</div>
            <button class="modal-btn" id="startBtn" onclick="startTimer()">START</button>
            <button class="modal-btn" onclick="closeModal()" style="background: var(--bg-tertiary);">CANCEL</button>
        </div>
    </div>

    <script>
        // Connect to Flask backend
        const API_URL = '';

        // Fetch and update vault status
        async function updateVaultStatus() {
            try {
                const response = await fetch(`${API_URL}/api/vault/status`);
                const data = await response.json();
                
                // Update CR display
                document.getElementById('crValue').textContent = data.collateral_ratio.toFixed(2);
                document.getElementById('currentYears').textContent = data.years_of_life;
                document.getElementById('streak').textContent = data.streak_days;
                document.getElementById('sugarRemaining').textContent = Math.max(0, 25 - (data.sugar_remaining || 0));
                document.getElementById('collateralToday').textContent = data.collateral_total.toFixed(1);
                document.getElementById('riskToday').textContent = data.risk_total.toFixed(1);
                
                // Update status styling
                updateCRDisplay(data.collateral_ratio, data.status);
            } catch (error) {
                console.error('Error fetching vault status:', error);
            }
        }

        // Update CR Display styling
        function updateCRDisplay(ratio, status) {
            const crDisplay = document.getElementById('crDisplay');
            const crStatus = document.getElementById('crStatus');
            
            // Remove all status classes
            crDisplay.className = 'cr-display';
            crStatus.className = 'cr-status';
            
            if (ratio >= 1.20) {
                crStatus.textContent = 'SAFE';
                crStatus.classList.add('status-safe');
            } else if (ratio >= 1.05) {
                crDisplay.classList.add('warning');
                crStatus.textContent = 'WATCH';
                crStatus.classList.add('status-watch');
            } else if (ratio >= 1.00) {
                crDisplay.classList.add('danger');
                crStatus.textContent = 'MARGIN CALL';
                crStatus.classList.add('status-margin');
            } else {
                crDisplay.classList.add('liquidation');
                crStatus.textContent = 'LIQUIDATED';
                crStatus.classList.add('status-liquidated');
            }
        }

        // Fetch and update ledger
        async function updateLedger() {
            try {
                const response = await fetch(`${API_URL}/api/ledger?limit=10`);
                const entries = await response.json();
                
                const ledgerFeed = document.getElementById('ledgerFeed');
                ledgerFeed.innerHTML = '';
                
                entries.forEach(entry => {
                    const time = new Date(entry.timestamp).toLocaleTimeString('en-US', { hour: '2-digit', minute: '2-digit' });
                    const entryEl = document.createElement('div');
                    entryEl.className = `ledger-entry ${entry.type}`;
                    entryEl.innerHTML = `
                        <span class="ledger-time">${time}</span>
                        <span class="ledger-text">${entry.description}</span>
                        <span class="ledger-impact ${entry.type === 'collateral' ? 'positive' : 'negative'}">
                            ${entry.impact > 0 ? '+' : ''}${entry.impact}
                        </span>
                    `;
                    ledgerFeed.appendChild(entryEl);
                });
            } catch (error) {
                console.error('Error fetching ledger:', error);
            }
        }

        // Log action to backend
        async function logAction(action) {
            try {
                const response = await fetch(`${API_URL}/api/actions/${action}`, {
                    method: 'POST'
                });
                const data = await response.json();
                
                if (data.success) {
                    // Refresh data
                    updateVaultStatus();
                    updateLedger();
                }
            } catch (error) {
                console.error('Error logging action:', error);
            }
        }

        function holdLine() {
            logAction('hold_line');
        }

        // Burn Craving Timer
        let timerInterval;
        let timeRemaining = 90;

        function burnCraving() {
            document.getElementById('burnModal').classList.add('active');
            timeRemaining = 90;
            document.getElementById('timer').textContent = timeRemaining;
        }

        function startTimer() {
            document.getElementById('startBtn').style.display = 'none';
            timerInterval = setInterval(() => {
                timeRemaining--;
                document.getElementById('timer').textContent = timeRemaining;
                
                if (timeRemaining <= 0) {
                    clearInterval(timerInterval);
                    completeTimer();
                }
            }, 1000);
        }

        async function completeTimer() {
            await logAction('burn_craving');
            closeModal();
        }

        function closeModal() {
            document.getElementById('burnModal').classList.remove('active');
            clearInterval(timerInterval);
            document.getElementById('startBtn').style.display = 'block';
        }

        // Update oracle status
        async function updateOracleStatus() {
            try {
                const response = await fetch(`${API_URL}/api/oracles/status`);
                const data = await response.json();
                
                data.oracles.forEach(oracle => {
                    let indicator;
                    if (oracle.name === 'MyFitnessPal') indicator = document.getElementById('mfpStatus');
                    else if (oracle.name === 'Oura') indicator = document.getElementById('ouraStatus');
                    else if (oracle.name === 'Withings') indicator = document.getElementById('withingsStatus');
                    
                    if (indicator) {
                        if (oracle.is_online) {
                            indicator.classList.remove('offline');
                        } else {
                            indicator.classList.add('offline');
                        }
                    }
                });
            } catch (error) {
                console.error('Error fetching oracle status:', error);
            }
        }

        // Initialize and set up periodic updates
        window.addEventListener('load', () => {
            updateVaultStatus();
            updateLedger();
            updateOracleStatus();
            
            // Update every 10 seconds
            setInterval(updateVaultStatus, 10000);
            setInterval(updateLedger, 15000);
            setInterval(updateOracleStatus, 30000);
        });
    </script>
</body>
</html>
EOF

echo "✅ Created templates/index.html"

# ============================================================================
# Create docker-compose.yml
# ============================================================================

cat > docker-compose.yml << 'EOF'
version: '3.8'

services:
  web:
    build: .
    ports:
      - "6000:6000"
    volumes:
      - ./:/app
      - vault_data:/app/instance
    environment:
      - FLASK_APP=app.py
      - FLASK_ENV=development
      - SECRET_KEY=vault-life-cdp-secret-2025
      - PORT=6000
    restart: unless-stopped
    networks:
      - vault_network

volumes:
  vault_data:

networks:
  vault_network:
    driver: bridge
EOF

echo "✅ Created docker-compose.yml"

# ============================================================================
# Create Dockerfile
# ============================================================================

cat > Dockerfile << 'EOF'
FROM python:3.11-slim

WORKDIR /app

# Install system dependencies
RUN apt-get update && apt-get install -y \
    gcc \
    && rm -rf /var/lib/apt/lists/*

# Copy requirements first for better caching
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt

# Copy application files
COPY . .

# Create necessary directories
RUN mkdir -p /app/instance /app/static /app/templates

# Expose port
EXPOSE 6000

# Run the application
CMD ["python", "app.py"]
EOF

echo "✅ Created Dockerfile"

# ============================================================================
# Create requirements.txt
# ============================================================================

cat > requirements.txt << 'EOF'
Flask==3.0.0
Flask-SQLAlchemy==3.1.1
Flask-CORS==4.0.0
requests==2.31.0
python-dotenv==1.0.0
gunicorn==21.2.0

# API integrations (uncomment when ready to use)
# myfitnesspal==2.0.0
# oura-ring==2.0.0
# tweepy==4.14.0
EOF

echo "✅ Created requirements.txt"

# ============================================================================
# Create .env file
# ============================================================================

cat > .env << 'EOF'
SECRET_KEY=vault-life-cdp-secret-2025
PORT=6000

# MyFitnessPal credentials (optional)
MFP_USERNAME=
MFP_PASSWORD=

# Oura API token (optional)
OURA_TOKEN=

# Withings API credentials (optional)
WITHINGS_CLIENT_ID=
WITHINGS_CLIENT_SECRET=
WITHINGS_ACCESS_TOKEN=

# Twitter API credentials (optional - for accountability posting)
TWITTER_API_KEY=
TWITTER_API_SECRET=
TWITTER_ACCESS_TOKEN=
TWITTER_ACCESS_TOKEN_SECRET=
EOF

echo "✅ Created .env"

# ============================================================================
# Create Makefile
# ============================================================================

cat > Makefile << 'EOF'
.PHONY: help build run stop clean logs shell sync test

help:
	@echo "Available commands:"
	@echo "  make build   - Build Docker containers"
	@echo "  make run     - Start the application"
	@echo "  make stop    - Stop the application"
	@echo "  make clean   - Remove containers and volumes"
	@echo "  make logs    - View application logs"
	@echo "  make shell   - Open shell in container"
	@echo "  make sync    - Sync health data from all oracles"
	@echo "  make test    - Run tests"

build:
	docker-compose build

run:
	docker-compose up -d
	@echo "✅ Life CDP running at http://localhost:6000"

stop:
	docker-compose down

clean:
	docker-compose down -v
	rm -f vault.db

logs:
	docker-compose logs -f

shell:
	docker-compose exec web /bin/bash

sync:
	curl -X POST http://localhost:6000/api/oracles/sync

test:
	docker-compose exec web python -m pytest tests/

dev:
	python app.py
EOF

echo "✅ Created Makefile"

# ============================================================================
# Create .gitignore
# ============================================================================

cat > .gitignore << 'EOF'
# Python
__pycache__/
*.py[cod]
*$py.class
*.so
.Python
env/
venv/
ENV/
env.bak/
venv.bak/
*.egg-info/
dist/
build/

# Flask
instance/
*.db
vault.db

# Environment
.env
.env.local
.env.*.local

# IDE
.vscode/
.idea/
*.swp
*.swo
*~

# OS
.DS_Store
Thumbs.db

# Docker
*.log
EOF

echo "✅ Created .gitignore"

# ============================================================================
# Create README.md
# ============================================================================

cat > README.md << 'EOF'
# Life CDP - Collateralized Debt Position for Health

**Sugar is liquidation. Ether compounds. So do you.**

A DeFi-inspired health tracking system that treats your body like a collateralized debt position (CDP). Every health decision either builds collateral or increases liquidation risk.

## 🚀 Quick Start

```bash
# Build and run with Docker
make build
make run

# Access the dashboard
http://localhost:6000
```

## 🎯 Core Concept

- **Unit of Account**: Years of Life (Starting: 47 → Goal: 1,000)
- **Collateral**: Healthy behaviors (exercise, protein, fiber, sleep)
- **Risk**: Sugar consumption and unhealthy choices
- **Collateral Ratio (CR)**: Your health position's safety margin
- **Liquidation**: When CR < 1.00 for 3 days (triggers reset protocol)

### Status Levels
- **SAFE** (CR ≥ 1.20): Green zone
- **WATCH** (1.05 ≤ CR < 1.20): Yellow zone
- **MARGIN CALL** (1.00 ≤ CR < 1.05): Red zone
- **LIQUIDATED** (CR < 1.00): Position closed

## 💻 Development

```bash
# View logs
make logs

# Stop application
make stop

# Reset everything
make clean
```

## 📊 API Endpoints

- `GET /` - Dashboard
- `GET /api/vault/status` - Current vault status
- `GET /api/ledger` - Transaction history
- `POST /api/actions/{action}` - Log health action
- `POST /api/oracles/sync` - Sync health data

**Remember: Sugar is liquidation. Ether compounds. So do you.**
EOF

echo "✅ Created README.md"

echo "
╔══════════════════════════════════════════╗
║         ✅ ALL FILES CREATED!             ║
╚══════════════════════════════════════════╝

Your Life CDP project is ready! 

Next steps:
1. Build the Docker containers:
   make build

2. Start the application:
   make run

3. Open your browser to:
   http://localhost:6000

4. (Optional) Add your health API credentials to .env

Sugar is liquidation. Ether compounds. So do you. 💪
"
