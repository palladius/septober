# encoding: utf-8

=begin
  TodosHelper — Presentation helpers for Septober Classic (Rails 3 / Ruby 1.9.3+
  compatible). Provides Google-style P0..P4 rounded-rectangle priority pills
  (P0 red, P1 orange, P2 yellow, P3-P4 green), readable todo index cards,
  cleaned description snippets, /tom prose self-link hydration, and /todos/:id
  Bento helpers.
=end

module TodosHelper
  # Priorities DB mapping: 1=P4, 2=P3, 3=P2, 4=P1, 5=P0
  $priorities_names  = %w{ ZERO very_low low normal high very_high }
  $priorities_colors = %w{ ZERO green green orange orange red }

  GOOGLE_PRIORITY_META = {
    5 => { :p => 0, :code => 'P0', :label => 'Critical', :color => '#ef4444', :db => 5 },
    4 => { :p => 1, :code => 'P1', :label => 'High',     :color => '#f97316', :db => 4 },
    3 => { :p => 2, :code => 'P2', :label => 'Normal',   :color => '#eab308', :db => 3 },
    2 => { :p => 3, :code => 'P3', :label => 'Low',      :color => '#22c55e', :db => 2 },
    1 => { :p => 4, :code => 'P4', :label => 'Backlog',  :color => '#10b981', :db => 1 }
  }

  PROJECT_DOT_COLORS = {
    'orange' => '#fb923c',
    'green'  => '#4ade80',
    'blue'   => '#60a5fa',
    'red'    => '#f87171',
    'grey'   => '#94a3b8',
    'gray'   => '#94a3b8',
    'yellow' => '#facc15',
    'purple' => '#c084fc',
    'violet' => '#a78bfa',
    'pink'   => '#f472b6',
    'cyan'   => '#22d3ee',
    'teal'   => '#2dd4bf',
    'black'  => '#cbd5e1',
    'white'  => '#e2e8f0'
  }

  def google_priority_level(db_priority)
    clamped = [[db_priority.to_i, 1].max, 5].min
    5 - clamped
  end

  def google_priority_meta(db_priority)
    clamped = [[db_priority.to_i, 1].max, 5].min
    GOOGLE_PRIORITY_META[clamped]
  end

  def google_priority_select_options
    [5, 4, 3, 2, 1].map do |db|
      m = GOOGLE_PRIORITY_META[db]
      ["#{m[:code]} · #{m[:label]}", db]
    end
  end

  def render_google_priority_pill(db_priority, opts = {})
    m = google_priority_meta(db_priority)
    size = opts[:size] || :md
    classes = ['gp-pill', "gp-p#{m[:p]}"]
    classes << "gp-pill-#{size}" if size && size != :md
    label_txt = opts[:show_label] ? "#{m[:code]} #{m[:label]}" : m[:code]
    content_tag(
      :span,
      label_txt,
      :class => classes.join(' '),
      :title => "#{m[:code]} · #{m[:label]} (priority #{m[:db]}/5)"
    )
  end

  def project_dot_hex(project)
    return '#94a3b8' unless project && project.respond_to?(:color)
    raw = project.color.to_s.strip.downcase
    return raw if raw =~ /\A#[0-9a-f]{3,6}\z/i
    PROJECT_DOT_COLORS[raw] || '#818cf8'
  end

  def render_project_pill(project)
    return ''.html_safe unless project
    dot_hex = project_dot_hex(project)
    name = ERB::Util.html_escape(project.name.to_s)
    inner = "<span class=\"sept-proj-dot\" style=\"background:#{dot_hex};\"></span>#{name}".html_safe
    link_to(inner, "/todos?add_project=#{CGI.escape(project.name.to_s)}", :class => 'sept-proj-pill', :title => "Filter by project: #{project.name}")
  end

  def extract_subagent_info(todo)
    return nil unless todo && todo.respond_to?(:user) && todo.user && todo.user.respond_to?(:agent?) && todo.user.agent?
    icon = todo.user.respond_to?(:resolved_agent_icon) ? todo.user.resolved_agent_icon : (todo.user.agent_icon.presence || '🤖')
    host = todo.user.respond_to?(:agent_host) ? (todo.user.agent_host.presence || 'cloud') : 'cloud'
    base_name = todo.user.username.to_s.split('.').last.to_s.capitalize
    raw_desc = todo.try(:description).to_s
    sub_name = nil
    if raw_desc =~ /\A\s*\[([A-Za-z0-9_]+)::([^\]]+)\]/
      sub_name = $2.strip
    elsif raw_desc =~ /Co-authored-by:\s*([A-Za-z0-9_]+)::([^<\n]+)/i
      sub_name = $2.strip
    end
    label = sub_name ? "#{base_name} · #{sub_name}" : base_name
    { :icon => icon, :label => label, :host => host, :username => todo.user.username.to_s }
  end

  def clean_todo_index_description(todo)
    raw = todo.try(:description).to_s.strip
    return nil if raw.empty? || raw =~ /\ATranslation missing:\s*en\.quick_created\z/i

    s = raw.dup
    # Strip redundant leading [Korybantes::Brunella] prefix (surfaced in agent chip)
    s.sub!(/\A\s*\[[A-Za-z0-9_]+::[^\]]+\]\s*/, '')
    # Strip noisy Co-authored-by trailers (parenthesized or bare)
    s.gsub!(/\s*\(Co-authored-by:[^)]*\)/i, '')
    s.gsub!(/\s*Co-authored-by:\s*[^\n]+/i, '')
    # Strip Collected via CLI / AutoProvisioned footers
    s.gsub!(/\s*Collected via [^\n]+/i, '')
    s.gsub!(/\s*--\s*\nAutoProvisioned[^\z]*/mi, '')
    # Collapse whitespace
    s.gsub!(/\s+/, ' ')
    s.strip!
    return nil if s.empty?

    # If description just repeats the title verbatim, hide redundant repetition
    title_norm = todo.name.to_s.downcase.gsub(/[^a-z0-9]+/, ' ').strip
    desc_norm  = s.downcase.gsub(/[^a-z0-9]+/, ' ').strip
    return nil if !title_norm.empty? && desc_norm == title_norm

    s
  end

  def render_todo_name(todo, opts = {})
    title_text = ERB::Util.html_escape(todo.name.to_s)
    klasses = ['sept-todo-title']
    klasses << (todo.done? ? 'is-done' : 'is-active')
    klasses << 'is-p0' if !todo.done? && todo.priority.to_i >= 5

    parts = []
    parts << link_to(title_text.html_safe, todo_path(todo), :class => klasses.join(' '), :title => "Open todo ##{todo.id}")

    if todo.respond_to?(:favorite?) && todo.favorite?
      parts << content_tag(:span, '★', :class => 'sept-title-star', :title => 'Favorite')
    end
    href = safe_todo_external_url(todo.try(:url))
    if href
      parts << link_to('↗', href, :target => '_blank', :rel => 'noopener noreferrer', :class => 'sept-title-ext', :title => "Open link: #{href}")
    end

    content_tag(:div, parts.join(' ').html_safe, :class => 'sept-title-row')
  end

  def render_where(todo)
    w = todo.try(:where).to_s.strip
    return ''.html_safe if w.empty?
    maps_url = todo_google_maps_external_url(w)
    link_to(
      "📍 #{ERB::Util.html_escape(w)}".html_safe,
      maps_url,
      :class => 'sept-meta-chip sept-where-chip',
      :target => '_blank',
      :rel => 'noopener noreferrer',
      :title => "Open #{w} in Google Maps"
    )
  end

  def render_agent_first_row_icon(todo)
    info = extract_subagent_info(todo)
    return ''.html_safe unless info
    content_tag(:span, info[:icon].html_safe, :class => 'agent_icon_inline', :title => "Autonomous Agent: #{info[:label]} on #{info[:host]}")
  end

  def render_agent_second_row_badge(todo)
    info = extract_subagent_info(todo)
    return ''.html_safe unless info
    label_html = "#{info[:icon]} #{ERB::Util.html_escape(info[:label])}".html_safe
    content_tag(:span, label_html, :class => 'sept-meta-chip sept-agent-chip', :title => "Created by #{info[:username]} on #{info[:host]}")
  end

  # Clean, scannable second section under the todo title:
  # Line A: cleaned description (clamped to 2 lines, no Co-authored-by email spam)
  # Line B: structured metadata pills (Project, Agent, Location, Progress, Tags)
  def render_todo_second_row(todo, opts = {})
    blocks = []

    clean_desc = clean_todo_index_description(todo)
    if clean_desc
      blocks << content_tag(:p, ERB::Util.html_escape(clean_desc), :class => 'sept-desc-preview')
    end

    meta_pills = []
    meta_pills << render_project_pill(todo.project) if todo.respond_to?(:project) && todo.project
    agent_badge = render_agent_second_row_badge(todo)
    meta_pills << agent_badge unless agent_badge.blank?
    meta_pills << render_where(todo) if todo.respond_to?(:where?) && todo.where?
    if todo.respond_to?(:progress_status?) && todo.progress_status?
      pct = [[todo.progress_status.to_i, 0].max, 100].min
      meta_pills << content_tag(:span, "#{pct}%", :class => 'sept-meta-chip sept-progress-chip', :title => "Progress: #{pct}%")
    end
    if todo.respond_to?(:still_hidden?) && todo.still_hidden?
      meta_pills << content_tag(:span, "💤 hidden #{time_ago_in_words(todo.hide_until)}", :class => 'sept-meta-chip sept-hidden-chip')
    end
    tags_html = render_tags(todo)
    meta_pills << tags_html unless tags_html.blank?

    unless meta_pills.empty?
      blocks << content_tag(:div, meta_pills.join(' ').html_safe, :class => 'sept-meta-bar')
    end

    content_tag(:div, blocks.join('').html_safe, :class => 'second_row sept-row-body')
  end

  def render_icon_grayable(icon_path, gray, opts = {})
    image_tag("#{icon_path}#{gray ? '-grey' : ''}.png", opts)
  end

  def render_icon_favorite(todo, opts = {})
    render_icon_grayable('icons/todo/favorite', !todo.favorite, opts.merge(:title => "Favorite is #{todo.favorite}"))
  end

  def priority_name(num)
    $priorities_names[num]
  end

  def render_priority_icon(priority, opts = {})
    render_google_priority_pill(priority, opts)
  end

  def eventual_link_priority(todo, raise_or_lower)
    new_priority = raise_or_lower ? todo.priority.to_i + 1 : todo.priority.to_i - 1
    exception_priority = raise_or_lower ? 5 : 1
    action = raise_or_lower ? 'raise' : 'lower'
    glyph  = raise_or_lower ? '▲' : '▼'

    if todo.priority.to_i == exception_priority
      return content_tag(:span, glyph, :class => 'sept-prio-step is-disabled', :title => "Can't #{action} further")
    end

    target_code = google_priority_meta(new_priority)[:code]
    link_to(
      glyph,
      "/todos/#{todo.id}/set_priority?new_priority=#{new_priority}",
      :class => "sept-prio-step is-#{action}",
      :title => "#{action.capitalize} priority to #{target_code}"
    )
  end

  # Fixed unclosed </table> bug + replaced nested legacy tables with sleek flex cluster:
  # [Checkmark Done Button] + [Super-Cute P0..P4 Pill] + [Subtle ▲/▼ Steppers]
  def render_todo_action_icons(todo, opts = {})
    parts = []

    if todo.done?
      parts << link_to('↺', "/todos/#{todo.id}/undone", :class => 'sept-done-btn is-done', :title => 'Reopen todo')
    else
      parts << link_to('✓', "/todos/#{todo.id}/done", :class => 'sept-done-btn', :title => t(:mark_as_done))
    end

    steppers = content_tag(
      :div,
      (eventual_link_priority(todo, true) + eventual_link_priority(todo, false)).html_safe,
      :class => 'sept-prio-steppers'
    )

    prio_group = content_tag(
      :div,
      (render_google_priority_pill(todo.priority) + steppers).html_safe,
      :class => 'sept-prio-control'
    )
    parts << prio_group

    content_tag(:div, parts.join('').html_safe, :class => 'sept-action-cluster')
  end

  def render_todo_icons(todo, opts = {})
    # Icons are now integrated cleanly into the title row, action cluster, and metadata bar
    ''.html_safe
  end

  def render_priority(todo)
    render_google_priority_pill(todo.priority, :show_label => true)
  end

  def render_todo_hide_until(todo)
    ret = todo.hide_until.to_s || '-'
    ret += content_tag(:i, " (#{t :in_the_future_particle} #{time_ago_in_words(todo.hide_until)})") if todo.hide_until
    ret.html_safe
  end

  def render_duetime(todo, opts = {})
    return content_tag(:span, '—', :class => 'sept-due-pill is-none') unless todo.due
    today = Date.today
    due_date = (todo.due.to_date rescue nil)
    return content_tag(:span, ERB::Util.html_escape(todo.due.to_s), :class => 'sept-due-pill is-none') unless due_date

    diff = (due_date - today).to_i
    if todo.done?
      content_tag(:span, due_date.strftime('%b %d'), :class => 'sept-due-pill is-done', :title => "Due #{due_date}")
    elsif diff < 0
      d = diff.abs
      lbl = d == 1 ? '1g fa' : "#{d}g fa"
      content_tag(:span, "⚠️ #{lbl}", :class => 'sept-due-pill is-overdue', :title => "Overdue since #{due_date}")
    elsif diff == 0
      content_tag(:span, '🔥 Oggi', :class => 'sept-due-pill is-today', :title => "Due today (#{due_date})")
    elsif diff <= 2
      lbl = diff == 1 ? 'Domani' : "tra #{diff}g"
      content_tag(:span, "⏰ #{lbl}", :class => 'sept-due-pill is-soon', :title => "Due #{due_date}")
    else
      content_tag(:span, "tra #{diff}g", :class => 'sept-due-pill is-future', :title => "Due #{due_date}")
    end
  end

  # Hydrates discursive Italian prose from /tom, turning ([#281]) or [#281] into
  # compact clickable /todos/281 pills without leaving orphaned parentheses.
  def render_tom_prose(text, todos_by_id = {})
    return ''.html_safe if text.to_s.strip.empty?
    escaped = ERB::Util.html_escape(text.to_s.strip)
    map = todos_by_id || {}
    hydrated = escaped.gsub(/(?:\(\s*\[#(\d+)\]\s*\)|\[#(\d+)\])/) do |_m|
      tid = ($1 || $2).to_i
      todo = map[tid] || map[tid.to_s]
      if todo
        pill = render_google_priority_pill(todo.priority, :size => :xs)
        short_title = todo.name.to_s.strip
        short_title = short_title[0, 22].rstrip + '…' if short_title.length > 24
        "<a href=\"/todos/#{tid}\" class=\"tom-inline-ref\" title=\"##{tid} · #{ERB::Util.html_escape(todo.name.to_s)}\">#{pill}<span class=\"tom-inline-id\">##{tid}</span><span class=\"tom-inline-title\">#{ERB::Util.html_escape(short_title)}</span></a>"
      else
        "<a href=\"/todos/#{tid}\" class=\"tom-inline-ref\"><span class=\"tom-inline-id\">##{tid}</span></a>"
      end
    end
    hydrated = hydrated.gsub(/<\/a>\s+([.,;:!?])/, '</a>\1')
    hydrated.html_safe
  end

  def safe_todo_external_url(raw_url)
    u = raw_url.to_s.strip
    return nil if u.empty?
    return nil if u =~ /\A\s*(javascript|data|vbscript):/i
    u = "https://#{u}" unless u =~ /\Ahttps?:\/\//i
    u
  end

  def todo_google_maps_embed_url(raw_where, aerial = true, zoom = 16)
    w = raw_where.to_s.strip
    return nil if w.empty?
    encoded = CGI.escape(w).gsub('!', '%21')
    map_mode = aerial ? 1 : 0
    z = [[zoom.to_i, 3].max, 20].min
    "https://www.google.com/maps/embed?origin=mfe&pb=!1m4!2m1!1s#{encoded}!5e#{map_mode}!6i#{z}"
  end

  def todo_google_maps_external_url(raw_where)
    w = raw_where.to_s.strip
    return nil if w.empty?
    "https://www.google.com/maps/search/?api=1&query=#{CGI.escape(w)}"
  end

  def render_todo_clickable_url(todo)
    href = safe_todo_external_url(todo.try(:url))
    return nil unless href
    display_url = ERB::Util.html_escape(todo.url.to_s.strip)
    badge = ''
    if href =~ /github\.com\/([^\/]+\/[^\/]+)\/(issues|pull)\/(\d+)/i
      repo = ERB::Util.html_escape($1)
      kind = $2.downcase == 'pull' ? 'PR' : 'Issue'
      num  = ERB::Util.html_escape($3)
      badge = "<span class='todo-url-chip'>GitHub #{kind} ##{num} · #{repo}</span> "
    end
    inner = "#{badge}<span class='todo-url-raw'>#{display_url}</span> <span class='todo-url-arrow'>↗</span>".html_safe
    link_to(inner, href, :target => '_blank', :rel => 'noopener noreferrer', :class => 'todo-url-link')
  end

  def render_todo_show_due(todo)
    return content_tag(:span, 'Nessuna scadenza', :class => 'todo-due-pill is-none') unless todo.due
    today = Date.today
    due_date = (todo.due.to_date rescue nil)
    return content_tag(:span, ERB::Util.html_escape(todo.due.to_s), :class => 'todo-due-pill is-none') unless due_date

    if todo.done?
      was_overdue = (due_date < today)
      suffix = was_overdue ? ' · completato (era scaduto)' : ' · completato'
      return content_tag(:span, "✓ <strong>#{due_date}</strong><span class='todo-due-rel'>#{suffix}</span>".html_safe, :class => 'todo-due-pill is-done')
    end

    diff = (due_date - today).to_i
    if diff < 0
      days_ago = diff.abs
      rel = days_ago == 1 ? 'ieri' : "#{days_ago} giorni fa"
      content_tag(:span, "⚠️ <strong>#{due_date}</strong> <span class='todo-due-rel'>· Scaduto (#{rel})</span>".html_safe, :class => 'todo-due-pill is-overdue')
    elsif diff == 0
      content_tag(:span, "🔥 <strong>#{due_date}</strong> <span class='todo-due-rel'>· Scade OGGI</span>".html_safe, :class => 'todo-due-pill is-today')
    elsif diff <= 2
      rel = diff == 1 ? 'domani' : "tra #{diff} giorni"
      content_tag(:span, "⏰ <strong>#{due_date}</strong> <span class='todo-due-rel'>· #{rel}</span>".html_safe, :class => 'todo-due-pill is-soon')
    else
      content_tag(:span, "📅 <strong>#{due_date}</strong> <span class='todo-due-rel'>· tra #{diff} giorni</span>".html_safe, :class => 'todo-due-pill is-future')
    end
  end

  def format_todo_description_parts(todo)
    raw = todo.try(:description).to_s.strip
    if raw.empty? || raw =~ /\ATranslation missing:\s*en\.quick_created\z/i
      return [nil, nil]
    end

    provenance = nil
    body = raw.dup
    if body.sub!(/\n*\s*(Collected via [^\n]+)\z/m, '')
      provenance = $1.strip
    elsif body.sub!(/\n*\s*(--\s*\nAutoProvisioned[^\z]*)\z/m, '')
      provenance = $1.gsub(/\s+/, ' ').sub(/\A--\s*/, '').strip
    end
    body.strip!

    escaped = ERB::Util.html_escape(body)
    linked = escaped.gsub(/(https?:\/\/[^\s<]+)/) do |match|
      clean = match.sub(/[.,;:!?\)]+\z/, '')
      trail = match[clean.length..-1] || ''
      "<a href=\"#{clean}\" target=\"_blank\" rel=\"noopener noreferrer\" class=\"todo-inline-link\">#{clean} ↗</a>#{trail}"
    end

    gh_href = safe_todo_external_url(todo.try(:url))
    if gh_href && gh_href =~ /\A(https?:\/\/github\.com\/[^\/]+\/[^\/]+)/i
      repo_base = $1
      linked = linked.gsub(/\bGHI\s+#(\d+)\b/i) do |m|
        issue_num = $1
        "<a href=\"#{repo_base}/issues/#{issue_num}\" target=\"_blank\" rel=\"noopener noreferrer\" class=\"todo-inline-link\">#{m} ↗</a>"
      end
    end

    [linked.empty? ? nil : linked.html_safe, provenance]
  end

  def render_dependency_item(dep_todo, role_label = nil)
    return ''.html_safe unless dep_todo
    is_done = dep_todo.done?
    is_overdue = (!is_done && dep_todo.overdue?)
    status_icon = is_done ? '✓' : '○'
    classes = ['todo-dep-item']
    classes << (is_done ? 'is-done' : 'is-active')
    classes << 'is-overdue' if is_overdue

    inner = ''
    inner << "<span class='todo-dep-status'>#{status_icon}</span>"
    inner << "<span class='todo-dep-role'>#{ERB::Util.html_escape(role_label)}</span>" if role_label
    inner << "<span class='todo-dep-id'>##{dep_todo.id}</span>"
    inner << "<span class='todo-dep-name'>#{ERB::Util.html_escape(dep_todo.name.to_s)}</span>"
    if dep_todo.project
      inner << "<span class='todo-dep-project'>#{ERB::Util.html_escape(dep_todo.project.name.to_s)}</span>"
    end
    if is_overdue && dep_todo.due
      inner << "<span class='todo-dep-overdue'>⚠️ #{dep_todo.due}</span>"
    elsif dep_todo.due && !is_done
      inner << "<span class='todo-dep-due'>📅 #{dep_todo.due}</span>"
    end

    link_to(inner.html_safe, todo_path(dep_todo), :class => classes.join(' '))
  end

  def family_projects_for_todo(user, todo = nil)
    ids = []
    if user
      ids.concat(user.respond_to?(:family_user_ids) ? user.family_user_ids : [user.id])
    end
    ids << todo.user_id if todo && todo.respond_to?(:user_id) && todo.user_id
    ids = ids.compact.uniq
    return [] if ids.empty?
    Project.find(:all, :conditions => ['user_id IN (?)', ids], :order => 'active DESC, id ASC') rescue []
  end

  def project_option_label(proj, viewer_user = nil)
    return '' unless proj
    base = proj.respond_to?(:active) && !proj.active ? "#{proj.name} (inattivo)" : proj.name.to_s
    if viewer_user && proj.respond_to?(:user_id) && proj.user_id && proj.user_id != viewer_user.id
      owner_name = (proj.user.username rescue "user##{proj.user_id}")
      "#{base} · #{owner_name}"
    else
      base
    end
  end

  def candidate_parent_todos_for(user, todo = nil)
    ids = []
    if user
      ids.concat(user.respond_to?(:family_user_ids) ? user.family_user_ids : [user.id])
    end
    ids << todo.user_id if todo && todo.respond_to?(:user_id) && todo.user_id
    ids = ids.compact.uniq
    return [] if ids.empty?
    cond_sql = 'user_id IN (?) AND (active = ? OR id = ?)'
    current_dep_id = (todo && todo.respond_to?(:depends_on_id) && todo.depends_on_id) ? todo.depends_on_id.to_i : -1
    list = Todo.find(:all, :conditions => [cond_sql, ids, true, current_dep_id], :order => 'priority DESC, id DESC', :limit => 150) rescue []
    if todo && todo.respond_to?(:id) && todo.id
      list = list.reject { |t| t.id == todo.id }
    end
    list
  end
end
