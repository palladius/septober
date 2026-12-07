# encoding: utf-8
module TagsHelper
  $TAGS_DEFAULT_INCLUDE_ICON = false
  $TAGS_DEFAULT_CSS_CLASS = 'sept-tag-pill'

  def render_tag(tag, opts = {})
    tag_name = tag.respond_to?(:name) ? tag.name.to_s : tag.to_s
    tag_id   = tag.respond_to?(:id) ? tag.id : nil
    href     = tag_id ? "/tags/#{tag_id}" : '#'
    css_cls  = opts[:class] || $TAGS_DEFAULT_CSS_CLASS
    link_to("##{ERB::Util.html_escape(tag_name)}".html_safe, href, :class => css_cls, :title => "Tag: #{tag_name}")
  end

  def render_tags(obj, opts = {})
    return ''.html_safe unless obj && obj.respond_to?(:tags) && obj.tags && !obj.tags.empty?
    items = obj.tags.map { |tag| render_tag(tag, opts) }.join(' ')
    content_tag(:span, items.html_safe, :class => 'sept-tags-group')
  end

  def get_tagger(tagging, opts = {})
    return nil unless tagging.tagger_type && tagging.tagger_id
    case tagging.tagger_type
    when 'User' then User.find(tagging.tagger_id)
    when 'Tag'  then Tag.find(tagging.tagger_id)
    else raise "Unknown Tagger type: #{tagging.tagger_type}"
    end
  end

  def render_tagging_tagger(tagging, opts = {})
    return '-' unless tagging.tagger_type && tagging.tagger_id
    tagger = get_tagger(tagging)
    link_to(tagger.to_s, tagger)
  end

  def render_tagging(obj, opts = {})
    str = ''
    if opts.fetch(:include_tagging, true)
      str += content_tag(:span, ('[Tagging ' + link_to("##{obj.id}", obj.tag) + '] ').html_safe, :class => :tagging)
    end
    str += link_to(
      obj.taggable.to_s,
      obj.taggable,
      :class => obj.taggable.class.to_s.downcase + ' ' + (obj.taggable.done? ? 'done' : 'undone')
    )
    str += " (by #{obj.taggable.user})" if opts.fetch(:include_ticket_user, false)
    str += " (tagged by #{render_tagging_tagger(obj)})" if opts.fetch(:include_tagger, false)
    content_tag(:span, str.html_safe, :class => :tagging).html_safe
  end
end
