#!/usr/bin/env python3
"""
Life CDP - Collateralized Debt Position for Health
A DeFi-inspired health tracking system where sugar equals liquidation risk
Updated with Oura SCORES focus (Sleep, Readiness, Activity)
"""

from flask import Flask, render_template, jsonify, request, send_from_directory
from flask_sqlalchemy import SQLAlchemy
from flask_cors import CORS
from datetime import datetime, timedelta, date
import os
import json
import requests
from typing import Dict, List, Optional
import hashlib
import time
from dotenv import load_dotenv

# Fix for MyFitnessPal keyring issues
os.environ['PYTHON_KEYRING_BACKEND'] = 'keyring.backends.null.Keyring'

# Load environment variables
load_dotenv()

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
    # NEW: Oura Scores
    sleep_score = db.Column(db.Float, default=0)
    readiness_score = db.Column(db.Float, default=0)
    activity_score = db.Column(db.Float, default=0)
    # Calculated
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
        
        # ========================================
        # OURA SCORES - The Real Intelligence
        # ========================================
        readiness = metrics.get('readiness_score', 0)
        sleep_score = metrics.get('sleep_score', 0)
        activity_score = metrics.get('activity_score', 0)
        
        # Readiness Score (your body's preparedness)
        if readiness >= 85:
            collateral += 3.0  # Optimal recovery
        elif readiness >= 70:
            collateral += 1.5  # Good recovery
        elif readiness > 0 and readiness < 60:
            risk += 2.0  # Poor recovery - body needs rest
        
        # Sleep Score (quality over quantity)
        if sleep_score >= 85:
            collateral += 2.5  # Excellent sleep
        elif sleep_score >= 70:
            collateral += 1.0  # Decent sleep
        elif sleep_score > 0 and sleep_score < 60:
            risk += 1.5  # Poor sleep quality
        
        # Activity Score (movement and balance)
        if activity_score >= 85:
            collateral += 2.0  # Hit activity goals
        elif activity_score >= 70:
            collateral += 1.0  # Good activity
        elif activity_score > 0 and activity_score < 50:
            risk += 1.0  # Too sedentary
        
        # Average score bonus (all three working together)
        if readiness > 0 and sleep_score > 0 and activity_score > 0:
            avg_score = (readiness + sleep_score + activity_score) / 3
            if avg_score >= 85:
                collateral += 2.0  # Optimal overall health
        
        # Process negative factors (risk)
        sugar_excess = max(0, metrics.get('sugar_grams', 0) - cls.SUGAR_DAILY_MAX)
        risk += abs(cls.WEIGHTS['sugar_per_gram']) * sugar_excess * 2  # Double penalty for excess
        
        # Sleep debt (only if no sleep score available)
        if sleep_score == 0:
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
# API INTEGRATIONS - REAL IMPLEMENTATIONS
# ============================================================================

class HealthOracles:
    """Integration with health tracking APIs - REAL IMPLEMENTATIONS"""
    
    @staticmethod
    def sync_myfitnesspal(username: str = None) -> Dict:
        """Sync with MyFitnessPal API - Currently broken, returns mock"""
        try:
            # Try to import myfitnesspal
            try:
                import myfitnesspal
            except ImportError:
                print("MyFitnessPal package not installed")
                return HealthOracles._mock_mfp_data()
            
            # Get credentials from environment
            username = username or os.environ.get('MFP_USERNAME')
            password = os.environ.get('MFP_PASSWORD')
            
            if not username or not password:
                print("MyFitnessPal credentials not found in environment")
                return HealthOracles._mock_mfp_data()
            
            # Note: MFP library is currently broken due to authentication changes
            print("MFP library has authentication issues, using mock data")
            return HealthOracles._mock_mfp_data()
            
        except Exception as e:
            print(f"MFP sync error: {str(e)}")
            return HealthOracles._mock_mfp_data()
    
    @staticmethod
    def sync_oura(token: str = None) -> Dict:
        """Sync with Oura Ring API v2 - SCORES FOCUSED with HRV"""
        try:
            token = token or os.environ.get('OURA_TOKEN')
            
            if not token:
                print("Oura token not found in environment")
                return HealthOracles._mock_oura_data()
            
            headers = {'Authorization': f'Bearer {token}'}
            today = date.today()
            yesterday = today - timedelta(days=1)
            week_ago = today - timedelta(days=7)
            
            scores = {}
            total_sleep_hours = 0
            
            # 1. Get SLEEP SCORE
            sleep_score_url = 'https://api.ouraring.com/v2/usercollection/daily_sleep'
            params = {'start_date': str(week_ago), 'end_date': str(today)}
            
            print("Fetching Oura Sleep Score...")
            response = requests.get(sleep_score_url, headers=headers, params=params)
            if response.status_code == 200:
                data = response.json()
                if data.get('data') and len(data['data']) > 0:
                    latest = data['data'][-1]
                    scores['sleep_score'] = latest.get('score', 0)
                    print(f"  Sleep Score: {scores['sleep_score']}")
            
            # 2. Get READINESS SCORE (most recent available)
            readiness_url = 'https://api.ouraring.com/v2/usercollection/daily_readiness'
            params = {'start_date': str(week_ago), 'end_date': str(today)}
            
            print("Fetching Oura Readiness Score...")
            response = requests.get(readiness_url, headers=headers, params=params)
            if response.status_code == 200:
                data = response.json()
                if data.get('data') and len(data['data']) > 0:
                    latest = data['data'][-1]
                    scores['readiness_score'] = latest.get('score', 0)
                    # Get HRV balance from contributors
                    contributors = latest.get('contributors', {})
                    hrv_balance = contributors.get('hrv_balance', 0)
                    print(f"  Readiness Score: {scores['readiness_score']} (HRV Balance: {hrv_balance})")
            
            # 3. Get ACTIVITY SCORE (most recent available)
            activity_url = 'https://api.ouraring.com/v2/usercollection/daily_activity'
            params = {'start_date': str(week_ago), 'end_date': str(today)}
            
            activity_minutes = 0
            steps = 0
            
            print("Fetching Oura Activity Score...")
            response = requests.get(activity_url, headers=headers, params=params)
            if response.status_code == 200:
                data = response.json()
                if data.get('data') and len(data['data']) > 0:
                    latest = data['data'][-1]
                    scores['activity_score'] = latest.get('score', 0)
                    # Get activity minutes (medium + high intensity)
                    medium = latest.get('medium_activity_minutes', 0)
                    high = latest.get('high_activity_minutes', 0)
                    activity_minutes = medium + high
                    steps = latest.get('steps', 0)
                    print(f"  Activity Score: {scores['activity_score']} ({steps} steps, {activity_minutes} active min)")
            
            # 4. Get total sleep hours and HRV (ALL periods including naps)
            sleep_url = 'https://api.ouraring.com/v2/usercollection/sleep'
            params = {'start_date': str(yesterday), 'end_date': str(today)}
            
            print("Fetching sleep periods and HRV...")
            response = requests.get(sleep_url, headers=headers, params=params)
            
            hrv_samples = []
            rhr_values = []
            
            if response.status_code == 200:
                data = response.json()
                for sleep in data.get('data', []):
                    duration = sleep.get('total_sleep_duration', 0)
                    hours = duration / 3600
                    sleep_type = sleep.get('type', 'unknown')
                    print(f"  - {sleep_type}: {hours:.1f} hours")
                    total_sleep_hours += hours
                    
                    # Extract HRV from items
                    hrv_data = sleep.get('hrv', {})
                    items = hrv_data.get('items', [])
                    # Filter out None values and collect HRV samples
                    valid_hrv = [h for h in items if h is not None]
                    if valid_hrv:
                        hrv_samples.extend(valid_hrv)
                        avg_period_hrv = sum(valid_hrv) / len(valid_hrv)
                        print(f"    HRV: {avg_period_hrv:.1f}ms (from {len(valid_hrv)} samples)")
                    
                    # Get RHR
                    rhr = sleep.get('average_heart_rate', 0)
                    if rhr > 0:
                        rhr_values.append(rhr)
            
            # Calculate average HRV from all samples
            avg_hrv = sum(hrv_samples) / len(hrv_samples) if hrv_samples else 0
            avg_rhr = sum(rhr_values) / len(rhr_values) if rhr_values else 0
            
            print(f"Total sleep: {total_sleep_hours:.1f} hours")
            print(f"Average HRV: {avg_hrv:.1f}ms (from {len(hrv_samples)} total samples)")
            print(f"Average RHR: {avg_rhr:.1f} bpm")
            
            print(f"\nOura sync successful!")
            
            return {
                'success': True,
                'data': {
                    'sleep_hours': round(total_sleep_hours, 1),
                    'sleep_score': scores.get('sleep_score', 0),
                    'readiness_score': scores.get('readiness_score', 0),
                    'activity_score': scores.get('activity_score', 0),
                    'activity_minutes': activity_minutes,
                    'hrv': round(avg_hrv, 1),
                    'rhr': round(avg_rhr, 1)
                }
            }
            
        except Exception as e:
            print(f"Oura sync error: {str(e)}")
            return HealthOracles._mock_oura_data()
    @staticmethod
    def sync_withings(token: str = None) -> Dict:
        """Sync with Withings Scale API"""
        try:
            access_token = token or os.environ.get('WITHINGS_ACCESS_TOKEN')
            
            if not access_token:
                print("Withings access token not found")
                return HealthOracles._mock_withings_data()
            
            # Withings API endpoint
            url = 'https://wbsapi.withings.net/measure'
            
            headers = {
                'Authorization': f'Bearer {access_token}'
            }
            
            # Get measurements from last 7 days
            params = {
                'action': 'getmeas',
                'meastype': '1,6,8',  # 1=Weight, 6=Fat %, 8=Muscle mass
                'category': 1,  # Real measurements
                'lastupdate': int((datetime.now() - timedelta(days=7)).timestamp())
            }
            
            print("Fetching Withings scale data...")
            response = requests.get(url, headers=headers, params=params)
            
            if response.status_code != 200:
                print(f"Withings API error: {response.status_code}")
                return HealthOracles._mock_withings_data()
            
            data = response.json()
            
            if data.get('status') != 0:
                print(f"Withings API returned error status: {data.get('status')}")
                return HealthOracles._mock_withings_data()
            
            # Parse measurements
            weight = 0
            body_fat = 0
            muscle_mass = 0
            
            measures = data.get('body', {}).get('measuregrps', [])
            if measures:
                latest = measures[0]  # Most recent measurement
                for measure in latest.get('measures', []):
                    value = measure['value'] * (10 ** measure['unit'])
                    
                    if measure['type'] == 1:  # Weight in kg
                        weight = value * 2.20462  # Convert to lbs
                    elif measure['type'] == 6:  # Fat %
                        body_fat = value
                    elif measure['type'] == 8:  # Muscle mass in kg
                        muscle_mass = value * 2.20462  # Convert to lbs
            
            result = {
                'success': True,
                'data': {
                    'weight': round(weight, 1),
                    'body_fat': round(body_fat, 1),
                    'muscle_mass': round(muscle_mass, 1)
                }
            }
            
            print(f"Withings sync successful: {weight:.1f} lbs, {body_fat:.1f}% fat")
            return result
            
        except Exception as e:
            print(f"Withings sync error: {str(e)}")
            return HealthOracles._mock_withings_data()
    
    # Mock data fallback methods - Now return ZEROS to indicate no real data
    @staticmethod
    def _mock_mfp_data() -> Dict:
        """Fallback mock data for MyFitnessPal - ZEROS indicate no real data"""
        return {
            'success': True,
            'data': {
                'sugar_grams': 0,
                'protein_grams': 0,
                'fiber_grams': 0,
                'calories': 0,
                'last_meal_time': datetime.now()
            }
        }
    
    @staticmethod
    def _mock_oura_data() -> Dict:
        """Fallback mock data for Oura - ZEROS indicate no real data"""
        return {
            'success': True,
            'data': {
                'sleep_hours': 0,
                'sleep_score': 0,
                'readiness_score': 0,
                'activity_score': 0,
                'activity_minutes': 0,
                'hrv': 0,
                'rhr': 0
            }
        }
    
    @staticmethod
    def _mock_withings_data() -> Dict:
        """Fallback mock data for Withings - ZEROS indicate no real data"""
        return {
            'success': True,
            'data': {
                'weight': 0,
                'body_fat': 0,
                'muscle_mass': 0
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
        try:
            try:
                import tweepy
            except ImportError:
                print("Tweepy not installed. Install with: pip install tweepy")
                print(f"Would post to Twitter: MARGIN CALL at {cr:.2f} CR")
                return False
            
            # Get Twitter credentials
            api_key = os.environ.get('TWITTER_API_KEY')
            api_secret = os.environ.get('TWITTER_API_SECRET')
            access_token = os.environ.get('TWITTER_ACCESS_TOKEN')
            access_token_secret = os.environ.get('TWITTER_ACCESS_TOKEN_SECRET')
            
            if not all([api_key, api_secret, access_token, access_token_secret]):
                print("Twitter credentials not found in environment")
                return False
            
            # Authenticate with Twitter
            auth = tweepy.OAuthHandler(api_key, api_secret)
            auth.set_access_token(access_token, access_token_secret)
            api = tweepy.API(auth)
            
            # Create the tweet
            message = f"⚠️ MARGIN CALL: Health CDP at {cr:.2f} CR. Sugar is liquidation. #LifeCDP #HealthVault"
            
            # Post the tweet
            api.update_status(message)
            print(f"Posted to Twitter: {message}")
            return True
            
        except Exception as e:
            print(f"Twitter post error: {str(e)}")
            return False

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
    if not vault:
        vault = VaultState()
        db.session.add(vault)
    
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
    if not vault:
        vault = VaultState()
        db.session.add(vault)
    
    vault.collateral_total += action_data['impact']
    vault.collateral_ratio = vault.collateral_total / vault.risk_total if vault.risk_total > 0 else 2.0
    
    db.session.commit()
    
    return jsonify({'success': True, 'impact': action_data['impact']})

@app.route('/api/oracles/sync', methods=['POST'])
def sync_oracles():
    """Sync all health data oracles"""
    results = {}
    
    # Sync MyFitnessPal
    print("\n=== Starting Oracle Sync ===")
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
        metrics.sleep_score = results['oura'].get('sleep_score', 0)
        metrics.readiness_score = results['oura'].get('readiness_score', 0)
        metrics.activity_score = results['oura'].get('activity_score', 0)
        metrics.hrv = results['oura'].get('hrv', 0)
        metrics.rhr = results['oura'].get('rhr', 0)
        metrics.exercise_minutes = results['oura'].get('activity_minutes', 0)
    
    if 'withings' in results:
        metrics.weight = results['withings']['weight']
    
    # Calculate new CR with SCORES
    calc_result = VaultCalculator.calculate_cr({
        'sugar_grams': metrics.sugar_grams,
        'protein_grams': metrics.protein_grams,
        'fiber_grams': metrics.fiber_grams,
        'sleep_hours': metrics.sleep_hours,
        'sleep_score': metrics.sleep_score,
        'readiness_score': metrics.readiness_score,
        'activity_score': metrics.activity_score,
        'zone2_minutes': metrics.exercise_minutes // 2,
        'intense_minutes': metrics.exercise_minutes // 3
    })
    
    metrics.collateral_earned = calc_result['collateral']
    metrics.risk_incurred = calc_result['risk']
    metrics.final_cr = calc_result['ratio']
    
    db.session.add(metrics)
    
    # Update vault state
    vault = VaultState.query.order_by(VaultState.timestamp.desc()).first()
    if not vault:
        vault = VaultState()
        db.session.add(vault)
    
    vault.collateral_ratio = calc_result['ratio']
    vault.status = calc_result['status']
    
    # Add ledger entries for synced data
    if 'myfitnesspal' in results and results['myfitnesspal']['sugar_grams'] > 0:
        entry = LedgerEntry(
            entry_type='risk' if metrics.sugar_grams > 25 else 'collateral',
            description=f"MFP: {metrics.sugar_grams}g sugar, {metrics.protein_grams}g protein",
            impact=-abs(calc_result['risk']) if metrics.sugar_grams > 25 else calc_result['collateral'],
            source='mfp'
        )
        db.session.add(entry)
    
    if 'oura' in results and results['oura']['sleep_hours'] > 0:
        # Create descriptive entry with scores
        scores_text = f"Sleep Score: {metrics.sleep_score}, Readiness: {metrics.readiness_score}, Activity: {metrics.activity_score}"
        entry = LedgerEntry(
            entry_type='collateral',
            description=f"Oura: {metrics.sleep_hours:.1f}h total sleep, {scores_text}",
            impact=metrics.sleep_hours * 0.1 + (metrics.readiness_score / 100),
            source='oura'
        )
        db.session.add(entry)
    
    db.session.commit()
    
    print(f"=== Sync Complete - CR: {calc_result['ratio']:.2f} ({calc_result['status']}) ===\n")
    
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
    
    if not vault:
        return jsonify({'error': 'No vault found'}), 404
    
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
# MANUAL FOOD ENTRY (Since MFP is broken)
# ============================================================================

@app.route('/api/food/manual', methods=['POST'])
def add_manual_food():
    """Manually add food data since MFP is broken"""
    data = request.json
    
    today = datetime.now().date()
    metrics = DailyMetrics.query.filter_by(date=today).first()
    if not metrics:
        metrics = DailyMetrics(date=today)
    
    # Update metrics
    metrics.sugar_grams = data.get('sugar', 0)
    metrics.protein_grams = data.get('protein', 0)
    metrics.fiber_grams = data.get('fiber', 0)
    
    db.session.add(metrics)
    
    # Add ledger entry
    entry = LedgerEntry(
        entry_type='risk' if metrics.sugar_grams > 25 else 'collateral',
        description=f"Food: {metrics.sugar_grams}g sugar, {metrics.protein_grams}g protein, {metrics.fiber_grams}g fiber",
        impact=-2 if metrics.sugar_grams > 25 else 1,
        source='manual'
    )
    db.session.add(entry)
    db.session.commit()
    
    return jsonify({'success': True, 'message': 'Food data logged manually'})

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
    print(f"🚀 Starting Life CDP on port {port}")
    print(f"📊 Dashboard: http://localhost:{port}")
    print(f"🔑 API credentials loaded from .env")
    print(f"💡 Note: MyFitnessPal API is currently broken - use manual food entry")
    app.run(host='0.0.0.0', port=port, debug=True)
