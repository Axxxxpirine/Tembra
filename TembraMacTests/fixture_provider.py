import http.server, json, threading, sys
# Stands in for the OpenAI Responses API: records the request, streams a fixed answer.
# Usage: fixture_provider.py <request-record.json>; prints the chosen port first.
answer = json.dumps({"overview": "Le devis est validé ; le planning suivra.", "topics": [],
                     "decisions": [{"text": "Valider le devis", "sources": ["P1"], "owner": "V1", "due": None}],
                     "questions": [{"text": "Question sans source", "sources": ["P99"], "owner": None, "due": None}],
                     "actions": [{"text": "Envoyer le planning", "sources": ["P2"], "owner": "V2", "due": "vendredi"}]}, ensure_ascii=False)
class H(http.server.BaseHTTPRequestHandler):
    def log_message(self,*a): pass
    def do_POST(self):
        body = self.rfile.read(int(self.headers['Content-Length']))
        open(sys.argv[1],'wb').write(body)
        item={'type':'message','id':'msg_1','role':'assistant','status':'completed','content':[{'type':'output_text','text':answer,'annotations':[]}]}
        self.send_response(200); self.send_header('Content-Type','text/event-stream'); self.end_headers()
        ev=[{'type':'response.created','response':{'id':'r1','status':'in_progress','output':[]}},
            {'type':'response.output_item.added','output_index':0,'item':{**item,'content':[],'status':'in_progress'}},
            {'type':'response.output_text.delta','item_id':'msg_1','output_index':0,'content_index':0,'delta':answer},
            {'type':'response.output_item.done','output_index':0,'item':item},
            {'type':'response.completed','response':{'id':'r1','status':'completed','output':[item],'usage':{'input_tokens':1,'output_tokens':1,'total_tokens':2}}}]
        for e in ev: self.wfile.write(('data: '+json.dumps(e)+'\n\n').encode()); self.wfile.flush()
s=http.server.HTTPServer(('127.0.0.1',0),H); print(s.server_port, flush=True); s.serve_forever()
