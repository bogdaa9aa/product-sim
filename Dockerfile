FROM ruby:3.3-slim

WORKDIR /app

# WEBrick was extracted from stdlib in Ruby 3.0+
RUN gem install webrick --no-document

COPY . .

ENV PORT=8080
EXPOSE 8080

CMD ["ruby", "server.rb"]
