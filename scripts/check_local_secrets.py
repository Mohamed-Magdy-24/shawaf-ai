#!/usr/bin/env python3
"""Check .env without printing secrets; never rewrites existing values."""
from pathlib import Path
import sys
p=Path(sys.argv[1] if len(sys.argv)>1 else '.env')
values={}
for line in p.read_text().splitlines():
    if '=' in line and not line.lstrip().startswith('#'):
        k,v=line.split('=',1);values[k.strip()]=v.strip().strip('"').strip("'")
aliases={'EDGED_JWT_SECRET':'JWT_SECRET','EDGED_TOKEN_SIGNING_KEY':'TOKEN_SIGNING_KEY','EDGED_ENCRYPTION_KEY':'ENCRYPTION_KEY'}
errors=[]
for canonical,legacy in aliases.items():
    if not values.get(canonical) and values.get(legacy):errors.append(canonical+': copy existing '+legacy+' value exactly, do not regenerate')
for key in ['POSTGRES_SUPER_PASSWORD','POSTGRES_MIGRATOR_PASSWORD','POSTGRES_RUNTIME_PASSWORD','POSTGRES_DISPATCHER_PASSWORD','EDGED_JWT_SECRET','EDGED_TOKEN_SIGNING_KEY','EDGED_ENCRYPTION_KEY','EDGED_VIDEO_GRANT_SECRET','EDGE_SERVICE_TOKEN','WORKER_CONTROL_TOKEN']:
    v=values.get(key,'');low=v.lower()
    minimum=32 if key=='EDGED_ENCRYPTION_KEY' else 24
    if len(v)<minimum or any(x in low for x in ['changeme','replace_with','local_dev_','secret_dev_pass']):errors.append(key+': missing, too short, or placeholder')
if values.get('WORKER_CONTROL_TOKEN') and values.get('WORKER_CONTROL_TOKEN') in [values.get('EDGE_SERVICE_TOKEN'),values.get('EDGED_WORKER_SHARED_TOKEN'),values.get('WORKER_TOKEN')]:errors.append('WORKER_CONTROL_TOKEN must differ from ingestion tokens')
if errors:
    print('\n'.join(errors));sys.exit(1)
print('Required local secret fields are populated and non-placeholder. This does not prove DB passwords match existing roles.')
