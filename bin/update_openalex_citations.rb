#!/usr/bin/env ruby

require 'bibtex'
require 'json'
require 'net/http'
require 'tempfile'
require 'yaml'

def normalize_doi(value)
  value.to_s.strip.downcase.sub(%r{\Ahttps?://doi\.org/}, '')
end

def openalex_citations(doi)
  escaped_doi = URI.encode_www_form_component(doi).gsub('%2F', '/')
  uri = URI("https://api.openalex.org/works/https://doi.org/#{escaped_doi}?select=id,doi,cited_by_count")
  response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 5, read_timeout: 8, max_retries: 0) do |http|
    http.get(uri.request_uri)
  end

  if response.is_a?(Net::HTTPNotFound)
    puts "No OpenAlex record for #{doi}."
    return nil
  end
  raise "OpenAlex returned HTTP #{response.code} for #{doi}." unless response.is_a?(Net::HTTPSuccess)

  work = JSON.parse(response.body)
  count = work.fetch('cited_by_count')
  url = work.fetch('id')
  unless normalize_doi(work.fetch('doi')) == doi && count.is_a?(Integer) && count >= 0 && url.is_a?(String) && url.match?(%r{\Ahttps://openalex\.org/W\d+\z})
    raise "Invalid OpenAlex record for #{doi}."
  end

  puts "OpenAlex reports #{count} citations for #{doi}."
  { 'citations' => count, 'url' => url }
end

def update_citations(bibliography_path, cache_path)
  dois = BibTeX.open(bibliography_path).entries.values.map { |entry| normalize_doi(entry[:doi]) }.reject(&:empty?).uniq
  papers = dois.filter_map do |doi|
    citation = openalex_citations(doi)
    [doi, citation] if citation
  end.to_h

  previous = YAML.safe_load_file(cache_path) if File.exist?(cache_path)
  if previous && previous.dig('metadata', 'source') == 'OpenAlex' && previous['papers'] == papers
    puts 'OpenAlex citation counts are unchanged.'
    return
  end

  data = {
    'metadata' => { 'source' => 'OpenAlex', 'last_updated' => Time.now.utc.strftime('%Y-%m-%d') },
    'papers' => papers.sort.to_h
  }
  Tempfile.create(['citations', '.yml'], File.dirname(cache_path)) do |temporary|
    temporary.write(YAML.dump(data))
    temporary.close
    File.rename(temporary.path, cache_path)
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    update_citations('_bibliography/papers.bib', '_data/citations.yml')
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError, OpenSSL::SSL::SSLError, JSON::ParserError, KeyError, RuntimeError => error
    abort "Unable to update OpenAlex citations: #{error.message}"
  end
end
