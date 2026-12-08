# N8N Incident Response & Escalation Procedures

## Incident Classification & SLAs

### Severity Levels

| Level | Name     | SLA Response | SLA Resolution | Examples                                               |
| ----- | -------- | ------------ | -------------- | ------------------------------------------------------ |
| P1    | Critical | 5 minutes    | 1 hour         | Complete outage, data loss, security breach            |
| P2    | High     | 15 minutes   | 4 hours        | Partial outage, severe degradation, major feature down |
| P3    | Medium   | 1 hour       | 8 hours        | Minor feature broken, workaround available             |
| P4    | Low      | 4 hours      | 48 hours       | Enhancement request, documentation issue               |

---

## P1: CRITICAL Incident Response

### Detection & Initial Response (0-5 minutes)

**Automated Triggers:**

- Pod down for 5+ minutes → Pagerduty CRITICAL alert
- Database unreachable → Pagerduty CRITICAL alert
- Authorization/security breach → Pagerduty CRITICAL alert

**Manual Detection:**

- User reports N8N completely inaccessible
- Mass workflow execution failures (> 50% failure rate)
- Data corruption detected

### Immediate Actions (5 minutes)

```bash
#!/bin/bash
# P1_INCIDENT_CHECKLIST.sh

echo "🚨 P1 INCIDENT RESPONSE INITIATED"
echo "Timestamp: $(date -u)"

# 1. ASSESS
echo "1. ASSESS - Gathering information..."
kubectl get all -n n8n
kubectl get events -n n8n --sort-by='.lastTimestamp' | tail -10

# 2. NOTIFY
echo "2. NOTIFY - Alerting team..."
# Send to Slack #n8n-critical
curl -X POST "$SLACK_WEBHOOK_CRITICAL" \
  -H 'Content-Type: application/json' \
  -d '{
    "text": "🚨 P1 INCIDENT: N8N Production Down",
    "attachments": [{
      "color": "danger",
      "text": "Initial assessment started. Check #n8n-incident for updates."
    }]
  }'

# 3. CREATE INCIDENT
echo "3. CREATE - Opening incident..."
# Open in PagerDuty with auto-assignment to on-call
pagerduty-cli incidents create \
  --title "N8N Production Outage - P1" \
  --service-id "$PAGERDUTY_N8N_SERVICE" \
  --urgency high

# 4. ESTABLISH INCIDENT CHANNEL
echo "4. CHANNEL - Creating Slack incident thread..."
# Use Slack incident management workflow

# 5. INITIAL DIAGNOSTICS
echo "5. DIAGNOSTICS - Running validation..."
bash scripts/02-deployment/03-validate.sh > /tmp/n8n_incident_diagnostics.txt
cat /tmp/n8n_incident_diagnostics.txt
```

### Triage & Investigation (5-30 minutes)

**Decision Tree:**

```
Is N8N Pod Running?
├─ NO → Pod Restart Required
│   ├─ Check pod logs for startup errors
│   ├─ If CrashLoopBackOff:
│   │   ├─ Rollback last Helm release
│   │   ├─ OR: Check environment variables
│   ├─ If Pending: Check node resources
│   └─ Restart: kubectl delete pod <pod-name>
│
├─ YES → Service Accessible?
│   ├─ NO → Network/Ingress Issue
│   │   ├─ Check NetworkPolicy (should allow ingress)
│   │   ├─ Check Ingress Controller status
│   │   ├─ Check TLS certificates validity
│   │   └─ Check Service endpoint
│   │
│   ├─ YES → Database Connected?
│   │   ├─ NO → PostgreSQL Issue
│   │   │   ├─ Verify database is running in Azure
│   │   │   ├─ Check connection string in secrets
│   │   │   ├─ Verify network connectivity
│   │   │   └─ Initiate restore from backup if corrupted
│   │   │
│   │   ├─ YES → Executions Running?
│   │   │   ├─ NO → Worker/Queue Issue
│   │   │   │   ├─ Check Redis connectivity
│   │   │   │   ├─ Check worker pod logs
│   │   │   │   └─ Scale up workers if backlogged
│   │   │   │
│   │   │   └─ YES → Check Specific Errors
│   │   │       ├─ Review recent execution logs
│   │   │       ├─ Identify affected workflows
│   │   │       └─ Apply targeted fix
```

### Resolution Timeline

| Time | Action                      | Owner                  | Status                 |
| ---- | --------------------------- | ---------------------- | ---------------------- |
| T+0  | Incident declared           | On-call Engineer       | IN PROGRESS            |
| T+5  | Initial assessment complete | On-call Engineer       | IN PROGRESS            |
| T+15 | Root cause identified       | On-call Engineer + SRE | IN PROGRESS            |
| T+30 | Mitigation applied          | On-call Engineer + SRE | RESOLVED or ESCALATION |
| T+60 | Service restored & verified | On-call Engineer       | RESOLVED               |

### Escalation Protocol

**If not resolved within 15 minutes:**
→ Escalate to SRE Lead + Database Administrator

**If not resolved within 30 minutes:**
→ Escalate to Platform Director + VP Engineering

**If data loss suspected:**
→ Immediately escalate to CISO + Legal

```bash
# Escalation notification template
curl -X POST "$SLACK_WEBHOOK_ESCALATION" \
  -H 'Content-Type: application/json' \
  -d '{
    "text": "⬆️ ESCALATING P1 INCIDENT",
    "attachments": [{
      "color": "warning",
      "title": "N8N Production Incident - 30 minute mark",
      "fields": [
        {"title": "Duration", "value": "30 minutes", "short": true},
        {"title": "Root Cause", "value": "Database connection pool exhausted", "short": true},
        {"title": "Action Required", "value": "Scale Azure DB or drain connections", "short": false}
      ]
    }]
  }'
```

---

## P2: HIGH Priority Response

### SLA: 15 minute response, 4 hour resolution

**Examples:**

- Single component down (worker service, but main service OK)
- 20-50% of workflows failing
- Significant performance degradation
- One integration broken

### Response Steps

```bash
# 1. Alert on-call engineer & secondary via Slack + PagerDuty
# 2. Open incident in PagerDuty with high urgency
# 3. Begin investigation in parallel with normal operations
# 4. Post hourly updates to #n8n-incidents Slack channel
# 5. If cause involves external service, notify that team

# Example: Worker service down
kubectl logs deployment/n8n-app-worker -n n8n --tail=100
kubectl describe deployment n8n-app-worker -n n8n
kubectl scale deployment n8n-app-worker --replicas=0 -n n8n
kubectl scale deployment n8n-app-worker --replicas=3 -n n8n
```

---

## P3: MEDIUM Priority Response

### SLA: 1 hour response, 8 hour resolution

**Examples:**

- Feature partially broken
- Slowness degradation (but functioning)
- Specific workflow failing (not infrastructure)
- Documentation/UI issue

### Response Steps

```bash
# 1. Acknowledge via email within 1 hour
# 2. Investigate during business hours
# 3. Provide status update every 4 hours
# 4. Escalate to P2 if customer impact increases

# Example: Single workflow failing
# - Check workflow logs in N8N UI
# - Verify all dependencies/credentials
# - Test with sample data
# - Disable workflow if blocking critical processes
# - Schedule fix in next sprint if not security-critical
```

---

## Incident Communication

### Initial Alert (Incident Declared)

**Template - Slack #n8n-incidents:**

```
:warning: INCIDENT DECLARED - P1 CRITICAL

*Title:* N8N Production Outage
*Severity:* P1 - Critical
*Reported By:* [Source]
*Started At:* [Time]
*Status:* Investigating

Initial Findings:
- [Finding 1]
- [Finding 2]

On-Call:
- Engineer: @[Name]
- SRE Lead: @[Name]

Channel: #n8n-incident-[INCIDENT-ID]

Next Update: Every 5-10 minutes until resolved
```

### Status Updates (Every 15-30 minutes for P1)

**Template:**

```
*Update #[N]* - [Time]

What we've done:
- Checked pod status
- Verified database connectivity

What we found:
- PostgreSQL connection limit reached (210/200 connections)

What's next:
- Scaling database to higher tier
- Estimated resolution: 15 minutes

Current impact: All executions blocked
```

### Resolution Notification

**Template:**

```
:white_check_mark: INCIDENT RESOLVED

*Duration:* 47 minutes
*Root Cause:* Database connection exhaustion due to worker pod leak
*Fix Applied:* Restarted worker pods + scaled database

*Verification:*
- ✓ All pods running
- ✓ Execution tests passing
- ✓ No errors in logs
- ✓ Performance baseline restored

*Post-Incident:* RCA scheduled for tomorrow 2 PM PST
```

---

## Post-Incident Review

### RCA (Root Cause Analysis) - Within 48 hours

**Format:**

```markdown
# Incident RCA #[Incident-ID]

## Timeline

- T+0: Alert triggered
- T+5: First response
- T+20: Root cause identified
- T+50: Resolved

## Root Cause

Worker pods accumulated open database connections due to connection leak
in application code. When connections exceeded pool limit, new jobs failed.

## Contributing Factors

1. Connection pool monitoring not configured
2. Worker pod resource limits not enforced
3. No automatic pod restart on connection leak detection

## Remediation Actions

| Action                                   | Owner    | Due Date | Priority |
| ---------------------------------------- | -------- | -------- | -------- |
| Fix connection leak in code              | Dev Team | [Date]   | P0       |
| Enable connection pool alerts            | Ops      | [Date]   | P0       |
| Add pod resource limits enforcement      | Ops      | [Date]   | P1       |
| Add automatic connection reset every 24h | Dev      | [Date]   | P2       |

## Prevention

- Code review for connection management patterns
- Automated testing for connection leaks
- Monitoring dashboards for connection pool usage
```

### Blameless Culture

```
This is a BLAMELESS POST-MORTEM.

We seek to understand how and why the incident happened
in a way that is focused on systems and processes, not people.

Assume good faith. Assume all participants acted rationally
given the information available at the time.
```

---

## On-Call Rotation & Escalation Matrix

```
Week:     Mon-Sun
Timezone: UTC

Primary On-Call:     [Name]  +1-XXX-XXX-XXXX  [email]
Secondary On-Call:   [Name]  +1-XXX-XXX-XXXX  [email]
Escalation Lead:     [Name]  +1-XXX-XXX-XXXX  [email]
```

### Escalation Paths

**Technical Issues:**

1. On-call Engineer
2. SRE Lead (if infrastructure issue)
3. Principal Engineer (if P1 unresolved > 30 min)
4. CTO (if data loss or security)

**Customer Communication:**

1. On-call Engineer
2. Support Manager
3. Sales Director (if enterprise customer)
4. VP Product (if critical feature affected)

---

## Incident Metrics & Reporting

### Track All Incidents

```yaml
Incident ID: INC-2025-001
Title: Database Connection Exhaustion
Severity: P1
Start Time: 2025-01-15 14:32 UTC
End Time: 2025-01-15 15:19 UTC
Duration: 47 minutes
Impact: All executions blocked = 100%
Root Cause: Connection leak in worker
Status: Resolved
RCA Date: 2025-01-16
Preventive Actions: 3
```

### Monthly Review

- Total incidents: [N]
- P1 incidents: [N] (target: < 1)
- Mean Time to Resolution (MTTR): [X minutes] (target: < 1 hour)
- Mean Time to Detection (MTTD): [X minutes] (target: < 5 min)
- Prevention effectiveness: [%] (target: > 80%)

---

**Document Version:** 1.0  
**Last Updated:** $(date)  
**Next Review:** Quarterly  
**Owner:** Incident Management Team
