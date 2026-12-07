# encoding: utf-8

=begin
  TomCruncher ("Top of Mind" /tom engine for Septober)

  Selects active P0 todos (priority == 5) plus active todos created in the last
  24-48h (configurable window: 24, 48, 72h), sends them to Gemini (via
  GEMINI_API_KEY / GOOGLE_API_KEY or Cloud Run Vertex AI metadata ADC token),
  and hydrates discursive Italian briefings where every referenced todo links
  back to /todos/:id.

  Ruby 1.9.3 + Ruby 3.3 compatible (no Ruby 2.3+ safe-navigation operator).
=end

require 'net/http'
require 'uri'
require 'json'
require 'date'
require 'time'

module TomCruncher
  DEFAULT_HOURS = 48
  ALLOWED_HOURS = [24, 48, 72]
  DEFAULT_MODEL = 'gemini-4-hydrogen'
  FALLBACK_MODEL = 'gemini-3.8-flash'
  DEFAULT_VERTEX_REGION = 'us-central1'

  SYSTEM_PROMPT_IT = <<-'PROMPT'.strip
Sei l'assistente personale "Top of Mind" di Riccardo Carlesso dentro Septober.
Ricevi una lista JSON di todo attivi scelti perché sono P0 (massima priorità, priority=5) oppure creati nelle ultime 24-48 ore.

OBIETTIVO:
Scrivi un briefing breve, incisivo, umano e DISCORSIVO in ITALIANO sulle massime priorità di adesso.
Scegli TU liberamente il criterio di raggruppamento più sensato e utile per questi todo specifici (per esempio: per luogo/viaggio come Dublino o Zurigo, per progetto come Septober, per ambito Lavoro vs Personale/Famiglia, o per orizzonte d'urgenza). Spiega brevemente perché hai scelto questa classificazione.

REGOLE RIGIDE:
1. Rispondi SOLO con un oggetto JSON valido (nessun markdown, nessun testo fuori dal JSON).
2. Usa SOLO gli ID presenti nell'input. NON inventare mai todo o ID inesistenti.
3. Ogni volta che menzioni un todo dentro `intro_italiano`, `narrative_italiano` o `closing_italiano`, inserisci il suo riferimento esatto nel formato `[#ID]` (esempio: `[#281]`). Questo verrà trasformato in link cliccabile `/todos/281`.
4. Metti in cima i cluster che contengono P0 o scadenze urgenti/scadute.
5. Includi tutti i todo ricevuti in almeno un cluster (così nessuno si perde).
6. Tono: naturale, concreto, caldo e diretto (zero burocratese, zero elenchi meccanici nei paragrafi narrativi).

SCHEMA JSON ATTESO:
{
  "headline": "Titolo sintetico e incisivo del giorno (max 80 caratteri)",
  "intro_italiano": "2-3 frasi discorsive in italiano che inquadrano subito i P0 caldi citando [#ID].",
  "grouping_strategy": "1 frase che spiega come hai deciso di classificare i todo oggi.",
  "clusters": [
    {
      "emoji": "✈️",
      "title": "Nome del gruppo scelto da te",
      "priority_tone": "critical | high | normal",
      "narrative_italiano": "2-4 frasi discorsive in italiano che collegano i todo del gruppo citando sempre [#ID].",
      "items": [
        {
          "id": 281,
          "why_now": "1 frase breve e concreta sul perché conta ora o qual è il prossimo passo."
        }
      ]
    }
  ],
  "closing_italiano": "1-2 frasi finali con il consiglio pratico su cosa fare nei prossimi 15 minuti citando [#ID]."
}
  PROMPT

  module_function

  def normalize_hours(raw_hours)
    h = raw_hours.to_i
    ALLOWED_HOURS.include?(h) ? h : DEFAULT_HOURS
  end

  def select_todos(todos, opts = {})
    hours = normalize_hours(opts[:hours] || opts['hours'] || DEFAULT_HOURS)
    now = opts[:now] || Time.now
    cutoff = now - (hours * 3600)

    p0_todos = []
    recent_todos = []
    reasons = {}
    selected_map = {}

    Array(todos).each do |todo|
      next unless todo_active?(todo)
      is_p0 = (todo.respond_to?(:priority) && todo.priority.to_i >= 5)
      ts = todo_timestamp(todo)
      is_recent = !ts.nil? && ts >= cutoff

      next unless is_p0 || is_recent

      tid = todo.id
      reasons[tid] = []
      if is_p0
        p0_todos << todo
        reasons[tid] << :p0
      end
      if is_recent
        recent_todos << todo
        reasons[tid] << :recent
      end
      selected_map[tid] = todo
    end

    ordered = sort_todos(selected_map.values)
    {
      :hours => hours,
      :cutoff => cutoff,
      :p0_todos => sort_todos(p0_todos),
      :recent_todos => sort_todos(recent_todos),
      :todos => ordered,
      :reasons => reasons
    }
  end

  def todo_active?(todo)
    return false unless todo
    if todo.respond_to?(:done?)
      return !todo.done?
    end
    todo.respond_to?(:active) ? !!todo.active : true
  end

  def todo_timestamp(todo)
    raw = nil
    raw = todo.created_at if todo.respond_to?(:created_at) && todo.created_at
    raw = todo.updated_at if raw.nil? && todo.respond_to?(:updated_at) && todo.updated_at
    return nil if raw.nil?
    return raw if raw.is_a?(Time)
    return raw.to_time if raw.respond_to?(:to_time)
    Time.parse(raw.to_s) rescue nil
  end

  def sort_todos(list)
    list.sort_by do |t|
      prio = t.respond_to?(:priority) ? t.priority.to_i : 3
      overdue_rank = (t.respond_to?(:overdue?) && t.overdue?) ? 0 : 1
      due_ord = begin
        (t.respond_to?(:due) && t.due) ? t.due.to_date.jd : 9_999_999
      rescue
        9_999_999
      end
      ts = todo_timestamp(t)
      recency = ts ? -ts.to_i : 0
      [-prio, overdue_rank, due_ord, recency, -(t.id.to_i)]
    end
  end

  def serialize_todo_for_llm(todo, reasons_for_todo = [])
    proj_name = (todo.respond_to?(:project) && todo.project) ? todo.project.name.to_s : 'none'
    author = (todo.respond_to?(:user) && todo.user) ? todo.user.username.to_s : 'palladius'
    tags = if todo.respond_to?(:tags) && todo.tags
             todo.tags.map { |tg| tg.respond_to?(:name) ? tg.name.to_s : tg.to_s }
           else
             []
           end
    desc = todo.respond_to?(:description) ? todo.description.to_s.strip : ''
    desc = desc[0, 360] if desc.length > 360
    prio_db = todo.respond_to?(:priority) ? todo.priority.to_i : 3
    gp = 5 - [[prio_db, 1].max, 5].min
    ts = todo_timestamp(todo)

    {
      :id => todo.id,
      :self_link => "/todos/#{todo.id}",
      :priority_code => "P#{gp}",
      :priority_db => prio_db,
      :name => todo.name.to_s,
      :description => desc,
      :project => proj_name,
      :tags => tags,
      :where => (todo.respond_to?(:where) ? todo.where.to_s.strip : ''),
      :due => (todo.respond_to?(:due) && todo.due) ? todo.due.to_s : nil,
      :overdue => (todo.respond_to?(:overdue?) ? !!todo.overdue? : false),
      :created_at => ts ? ts.iso8601 : nil,
      :author => author,
      :included_because => Array(reasons_for_todo).map(&:to_s)
    }
  end

  def build_user_prompt(todos, opts = {})
    hours = normalize_hours(opts[:hours] || DEFAULT_HOURS)
    reasons = opts[:reasons] || {}
    payload = {
      :today => Date.today.to_s,
      :window_hours => hours,
      :total_selected => todos.size,
      :todos => todos.map { |t| serialize_todo_for_llm(t, reasons[t.id]) }
    }
    "Ecco i todo Top of Mind di oggi (P0 + creati nelle ultime #{hours} ore).\n" \
    "Classificali come ritieni più intelligente e scrivimi il briefing discorsivo in italiano:\n\n" +
      JSON.generate(payload)
  end

  def crunch(todos, opts = {})
    if todos.nil? || todos.empty?
      return {
        :ok => true,
        :empty => true,
        :provider => 'none',
        :model => resolved_model(opts),
        :headline => 'Mente libera: nessun P0 o todo recente!',
        :intro_italiano => 'Ottima notizia Riccardo: non ci sono todo P0 attivi né nuovi todo nelle ultime ore. Goditi la calma o aggiungi il prossimo obiettivo.',
        :grouping_strategy => 'Nessun todo da classificare.',
        :clusters => [],
        :closing_italiano => 'Tutto pulito!'
      }
    end

    model = resolved_model(opts)
    user_prompt = build_user_prompt(todos, opts)

    api_key = opts[:api_key] || ENV['GEMINI_API_KEY'] || ENV['GOOGLE_API_KEY']
    if api_key && !api_key.to_s.strip.empty?
      raw = call_gemini_api_with_fallback(api_key.to_s.strip, model, user_prompt, opts)
      return parse_and_hydrate(raw, todos)
    end

    # Try Cloud Run Vertex AI via GCE metadata server ADC token
    vertex_res = call_vertex_via_metadata(model, user_prompt, opts)
    parse_and_hydrate(vertex_res, todos)
  rescue => e
    broken_result("eccezione interna: #{e.class}: #{e.message}", 'none', resolved_model(opts))
  end

  def resolved_model(opts = {})
    m = opts[:model] || ENV['SEPTOBER_TOM_MODEL'] || ENV['GEMINI_MODEL'] || DEFAULT_MODEL
    m.to_s.strip.empty? ? DEFAULT_MODEL : m.to_s.strip
  end

  def broken_result(reason, provider = 'none', model = DEFAULT_MODEL)
    {
      :ok => false,
      :error => "error, gemini broken (#{reason})",
      :provider => provider,
      :model => model
    }
  end

  def call_gemini_api_with_fallback(api_key, model, user_prompt, opts = {})
    res = call_gemini_api(api_key, model, user_prompt, opts)
    if !res[:ok] && model != FALLBACK_MODEL
      fallback_res = call_gemini_api(api_key, FALLBACK_MODEL, user_prompt, opts)
      return fallback_res if fallback_res[:ok]
      return broken_result(
        "#{model} fallito (#{res[:error]}); fallback #{FALLBACK_MODEL} fallito (#{fallback_res[:error]})",
        'gemini-api',
        "#{model}->#{FALLBACK_MODEL}"
      )
    end
    res
  end

  def call_gemini_api(api_key, model, user_prompt, opts = {})
    endpoint = "https://generativelanguage.googleapis.com/v1beta/models/#{URI.encode_www_form_component(model)}:generateContent?key=#{URI.encode_www_form_component(api_key)}"
    body = gemini_request_payload(user_prompt)
    resp = http_post_json(endpoint, body, {}, opts)
    return broken_result(resp[:error], 'gemini-api', model).merge(:http_code => resp[:http_code]) unless resp[:ok]
    { :ok => true, :text => extract_gemini_text(resp[:json]), :provider => 'gemini-api', :model => model }
  end

  def call_vertex_via_metadata(model, user_prompt, opts = {})
    token = fetch_metadata('/computeMetadata/v1/instance/service-accounts/default/token', opts)
    if token.nil?
      return broken_result('GEMINI_API_KEY non impostata e metadata server GCP non raggiungibile', 'none', model)
    end
    parsed_token = JSON.parse(token) rescue nil
    access_token = parsed_token && parsed_token['access_token']
    if access_token.nil? || access_token.to_s.empty?
      return broken_result('token ADC Vertex AI vuoto', 'vertex-ai', model)
    end

    project_id = ENV['GOOGLE_CLOUD_PROJECT'] || ENV['GCP_PROJECT'] || fetch_metadata('/computeMetadata/v1/project/project-id', opts)
    if project_id.nil? || project_id.to_s.strip.empty?
      return broken_result('GOOGLE_CLOUD_PROJECT non rilevato per Vertex AI', 'vertex-ai', model)
    end

    region = ENV['VERTEX_AI_REGION'] || ENV['GOOGLE_CLOUD_REGION'] || DEFAULT_VERTEX_REGION
    headers = { 'Authorization' => "Bearer #{access_token}" }
    models_to_try = [model]
    models_to_try << FALLBACK_MODEL unless models_to_try.include?(FALLBACK_MODEL)

    last_err = nil
    models_to_try.each do |vertex_model|
      endpoint = "https://#{region}-aiplatform.googleapis.com/v1/projects/#{project_id.strip}/locations/#{region}/publishers/google/models/#{vertex_model}:generateContent"
      resp = http_post_json(endpoint, gemini_request_payload(user_prompt), headers, opts)
      if resp[:ok]
        return { :ok => true, :text => extract_gemini_text(resp[:json]), :provider => 'vertex-ai', :model => vertex_model }
      end
      last_err = "#{vertex_model}: #{resp[:error]}"
    end
    broken_result(last_err || 'errore Vertex AI sconosciuto', 'vertex-ai', models_to_try.join('->'))
  end

  def fetch_metadata(path, opts = {})
    return nil if opts[:skip_metadata]
    uri = URI.parse("http://metadata.google.internal#{path}")
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = 1.5
    http.read_timeout = 2.0
    req = Net::HTTP::Get.new(uri.request_uri)
    req['Metadata-Flavor'] = 'Google'
    res = http.request(req)
    res.code.to_i == 200 ? res.body.to_s.strip : nil
  rescue
    nil
  end

  def gemini_request_payload(user_prompt)
    {
      'systemInstruction' => {
        'parts' => [{ 'text' => SYSTEM_PROMPT_IT }]
      },
      'contents' => [
        {
          'role' => 'user',
          'parts' => [{ 'text' => user_prompt }]
        }
      ],
      'generationConfig' => {
        'temperature' => 0.35,
        'responseMimeType' => 'application/json'
      }
    }
  end

  def http_post_json(url, payload, extra_headers = {}, opts = {})
    if opts[:http_requester]
      return opts[:http_requester].call(url, payload, extra_headers)
    end
    uri = URI.parse(url)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = (uri.scheme == 'https')
    http.open_timeout = opts[:open_timeout] || 5
    http.read_timeout = opts[:read_timeout] || 18

    req = Net::HTTP::Post.new(uri.request_uri)
    req['Content-Type'] = 'application/json; charset=utf-8'
    extra_headers.each { |k, v| req[k] = v }
    req.body = JSON.generate(payload)

    res = http.request(req)
    code = res.code.to_i
    if code >= 200 && code < 300
      parsed = JSON.parse(res.body.to_s)
      { :ok => true, :http_code => code, :json => parsed }
    else
      snippet = res.body.to_s.gsub(/\s+/, ' ')[0, 160]
      { :ok => false, :http_code => code, :error => "HTTP #{code}: #{snippet}" }
    end
  rescue => e
    { :ok => false, :http_code => 0, :error => "#{e.class}: #{e.message}" }
  end

  def extract_gemini_text(json)
    return nil unless json.is_a?(Hash)
    candidates = json['candidates']
    return nil unless candidates.is_a?(Array) && !candidates.empty?
    content = candidates[0]['content']
    return nil unless content.is_a?(Hash) && content['parts'].is_a?(Array)
    content['parts'].map { |p| p['text'].to_s }.join("\n").strip
  end

  def parse_and_hydrate(raw_res, todos)
    return raw_res unless raw_res && raw_res[:ok]
    text = raw_res[:text].to_s.strip
    if text.empty?
      return broken_result('risposta Gemini vuota', raw_res[:provider], raw_res[:model])
    end

    # Strip accidental markdown code fences if present
    cleaned = text.sub(/\A```(?:json)?\s*/i, '').sub(/\s*```\z/, '').strip
    parsed = JSON.parse(cleaned)
    unless parsed.is_a?(Hash)
      return broken_result('JSON Gemini non valido (atteso oggetto)', raw_res[:provider], raw_res[:model])
    end

    hydrate_result(parsed, todos, :provider => raw_res[:provider], :model => raw_res[:model])
  rescue JSON::ParserError => e
    broken_result("JSON malformato da Gemini: #{e.message[0, 80]}", raw_res[:provider], raw_res[:model])
  end

  def hydrate_result(parsed_json, todos, meta = {})
    by_id = {}
    Array(todos).each { |t| by_id[t.id.to_i] = t }

    seen_ids = {}
    hydrated_clusters = []

    Array(parsed_json['clusters']).each do |cl|
      next unless cl.is_a?(Hash)
      items = []
      Array(cl['items']).each do |item|
        tid = item.is_a?(Hash) ? (item['id'] || item[:id]).to_i : item.to_i
        todo = by_id[tid]
        next unless todo
        seen_ids[tid] = true
        why_now = item.is_a?(Hash) ? (item['why_now'] || item[:why_now]).to_s.strip : ''
        items << {
          :id => tid,
          :todo => todo,
          :href => "/todos/#{tid}",
          :why_now => why_now
        }
      end
      next if items.empty?

      tone = cl['priority_tone'].to_s.downcase
      tone = 'normal' unless %w[critical high normal].include?(tone)
      # Elevate tone automatically if cluster contains a P0
      if items.any? { |it| it[:todo].respond_to?(:priority) && it[:todo].priority.to_i >= 5 }
        tone = 'critical'
      end

      hydrated_clusters << {
        :emoji => (cl['emoji'].to_s.strip.empty? ? '📌' : cl['emoji'].to_s.strip),
        :title => (cl['title'].to_s.strip.empty? ? 'Priorità' : cl['title'].to_s.strip),
        :priority_tone => tone,
        :narrative_italiano => cl['narrative_italiano'].to_s.strip,
        :items => items
      }
    end

    # Safety net: never drop any selected P0 or recent todo if the LLM forgot it
    missing = Array(todos).reject { |t| seen_ids[t.id.to_i] }
    unless missing.empty?
      hydrated_clusters << {
        :emoji => '📌',
        :title => 'Altri todo in evidenza',
        :priority_tone => missing.any? { |t| t.priority.to_i >= 5 } ? 'critical' : 'normal',
        :narrative_italiano => 'Questi todo rientrano nei P0 o nelle ultime ore e meritano comunque un colpo d’occhio rapido: ' +
          missing.map { |t| "[##{t.id}]" }.join(', ') + '.',
        :items => missing.map { |t| { :id => t.id, :todo => t, :href => "/todos/#{t.id}", :why_now => 'Incluso automaticamente per non perdere nulla.' } }
      }
    end

    {
      :ok => true,
      :empty => false,
      :provider => meta[:provider] || 'gemini-api',
      :model => meta[:model] || DEFAULT_MODEL,
      :headline => parsed_json['headline'].to_s.strip,
      :intro_italiano => parsed_json['intro_italiano'].to_s.strip,
      :grouping_strategy => parsed_json['grouping_strategy'].to_s.strip,
      :clusters => hydrated_clusters,
      :closing_italiano => parsed_json['closing_italiano'].to_s.strip,
      :todos_by_id => by_id
    }
  end
end
